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

## 五、链上证据（待部署后填）

| 环节 | 链 | 交易哈希 |
|---|---|---|
| ① 源链事件 | Sepolia | 待补 |
| ② Reactive `react()` | Lasna | 待补 |
| ③ 目标链 `GuardianSwept` | Sepolia | 待补 |

合约地址：TOKEN / REACTIVE / GUARDIAN 待部署后填。
