# ColdSwitch 架构设计（D8 三段时序图）

## 一、三段时序（Mermaid）

```mermaid
sequenceDiagram
    participant H as 热钱包 HOT (Sepolia)
    participant T as TestToken (Sepolia)
    participant R as ColdSwitchReactive (Lasna)
    participant S as Reactive 系统合约 0x8888…
    participant P as Callback Proxy (Sepolia)
    participant G as Guardian (Sepolia)
    participant C as 冷钱包 COLD

    H->>T: transfer(to, 60 TEST)
    T-->>S: emit Transfer(from=HOT, to, value)
    S->>R: react(LogRecord) onlySystem
    Note over R: topic0=Transfer ∧ topic1=HOT<br/>∧ value≥50 ∧ 未处理 ∧ 单次≤100<br/>∧ 累计≤500 → 全用 return 过滤
    R->>S: requestCallbackV_1_0(Guardian, payload)
    S->>P: 投递回调（注入 reactive 地址到首参）
    P->>G: onSweep(reactive, txHash, value)
    Note over G: onlyServiceProvider<br/>onlyCallbackSender(reactive)
    G->>T: transferFrom(HOT, COLD, min(余额,授权))
    T-->>C: 资产到账
    G-->>G: emit GuardianSwept
```

## 二、四个设计问题的答案

| 问题 | 答案 |
|---|---|
| 源链事件长什么样 | ERC-20 `Transfer(from indexed, to indexed, value)`；`topic0` 稳定，`topic1 = from = 热钱包`，用一个 indexed 参数做精确过滤 |
| `react()` 判断什么 | `topic0` 匹配 Transfer、`topic1` 等于热钱包、`value ≥ threshold`、未处理过（txHash+logIndex 幂等）、单次 ≤ maxSingle、累计 ≤ maxTotal；全部 `return` 早退，不 revert |
| 目标链做什么 | Guardian 把 `min(热钱包余额, 授权额度)` 的代币转到**写死的** COLD_WALLET，emit `GuardianSwept` |
| 失败了怎么办 | 余额耗尽产生 debt → 合约静默停摆（`topUp` 清债恢复）；目标链交易失败 → 不重复 sweep；冒充回调 → 两道权限拒绝；N 次后自动退订 |

## 三、订阅参数（六项，退订必须完全一致）

```
chainId     = 11155111 (Sepolia)
contract    = TOKEN 地址
topic0      = keccak256("Transfer(address,address,uint256)")
topic1      = uint256(uint160(HOT_WALLET))
topic2      = REACTIVE_IGNORE
topic3      = REACTIVE_IGNORE
```

## 四、部署顺序与地址依赖

```
TestToken ─┐
           ├─→ ColdSwitchReactive(Lasna) ──setRecipient──→ Guardian(Sepolia)
HOT / COLD ┘         ↑                                        ↑
                  构造时订阅                          构造时锁定 reactive 地址
                                                              ↑
                                                    HOT approve(Guardian, MAX_TOTAL)
```

Guardian 的 `_CALLBACK_SENDER` 是 immutable，**填错只能重新部署**。

## 五、链上证据（2026-11-29 实测）

| 环节 | 链 | 交易哈希 |
|---|---|---|
| ① 源链 Transfer | Sepolia | `0x7368eb7e99febd1fb7b565d359b755eed0dc5ad3b8b6b7fe3dc2950a56522df2` |
| ② Reactive `Watched`/`react()` | Lasna | `0x8cbb2dc5452f86421658af7b3b3793bc5076c33aae0ca8e05afab5a75ae35687` |
| ③ 目标链 `GuardianSwept` | Sepolia | `0x2266055a91d72c2a4ea3b3e97fa328f5ca6f2944b80c9f76296bf40032ca77d7` |

**因果链**：② 的 `Watched` 事件 data 前 32 字节 = `0x7368eb7e…`，正是 ① 的源链 txHash；③ 的 `GuardianSwept` topics 里 reactive = ② 所在合约、hot/cold 与订阅绑定一致。

**状态核验**：`remaining` 5→4、`sweptTotal` 60 TEST、`lastReactBlock` 9508427、`sweepCount` 1、冷钱包 500→560 TEST、`debt` 0。

**合约地址**：
- TestToken (Sepolia) `0x917e87Be1e5FB3428381b18eec82CD8B08a48627`
- ColdSwitchReactive (Lasna) `0x4cb06EB11CA96A34e8dC0B642C8b383eD2B8817e`
- Guardian (Sepolia) `0x9857185DF47156fde884c18AfD568278B764DDEA`

## 六、踩坑记录（给复现者）

1. **publicnode gas 低估**：`forge script --broadcast` 部署时 `gasUsed == gasLimit` → OOG。改为 `cast send --create` + `cast estimate --create` 实测后显式给 gasLimit（TestToken 4M / Reactive 2M / Guardian 5M）。
2. **Guardian 搬资产额度**：最初直接搬 `balanceOf(HOT)`，因超过 approve 额度被 `allowance` 拒绝。改为 `min(余额, 授权额度)`，符合「有限授权」安全边界。
3. **Callback Proxy 新旧地址**：2026-11 Omni 升级后 Sepolia Proxy 换成 `0xAa14d9Cd…`，旧地址不再投递。
