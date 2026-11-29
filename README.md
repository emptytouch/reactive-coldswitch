# Reactive ColdSwitch

> 热钱包发生异常大额转出时，由 Reactive Network 在链上自动判断，并立刻把剩余资产切到冷钱包、发出告警——不用自己跑 7×24 盯链的机器人。

- **赛道**：2 · Set It and Forget It（个人自动化）
- **场景**：场景手册 2 · 钱包守护
- **网络**：源链 / 目标链 Ethereum Sepolia，Reactive 侧 Lasna（均为测试网）
- **状态**：D8 骨架完成 + D9 链路跑通，`forge test` 11/11 通过，三笔链上交易已核验

---

## 1. 解决什么问题 / 局限

热钱包私钥一旦泄露，从发现异常到手工转走剩余资产往往只有几分钟，人没法 7×24 盯链。ColdSwitch 把「发现大额转出 → 保护剩余资产」写进合约，由 Reactive 网络监听并代发交易。

**安全边界（必须说明）**：
- 本合约**不能撤销**已经发生的转账，也**不能保证**抢在攻击者之前搬走资产；
- Guardian 只能搬**热钱包事先授权、额度受限**的测试资产（`min(余额, 授权额度)`），不对无限授权负责；
- 只用于测试网演示，不用于实盘资产。

## 2. 三段链路

```
① 源链 Sepolia
   热钱包 0xHOT 转出 TEST → emit Transfer(from=HOT, to, value)
   topic0 = keccak256("Transfer(address,address,uint256)")
   topic1 = HOT（indexed）  ← 订阅时锁定，只听热钱包转出

② Reactive（Lasna）  ColdSwitchReactive.react() onlySystem
   topic0 匹配 ∧ topic1=HOT ∧ value≥阈值
   ∧ 未处理过（幂等）∧ 单次≤上限 ∧ 累计≤上限
   → 全部用 return 过滤（revert 照样收费）
   → requestCallbackV_1_0(目标链 Guardian)

③ 目标链 Sepolia  Guardian.onSweep() onlyServiceProvider + onlyCallbackSender
   → 把 min(热钱包余额, 授权额度) 的资产转到写死的 COLD_WALLET
   → emit GuardianSwept
```

详细设计见 [docs/architecture.md](docs/architecture.md)。

## 3. 安装

```bash
git clone https://github.com/emptytouch/reactive-coldswitch.git
cd reactive-coldswitch
forge build
cp .env.example .env    # 填入你自己的测试网参数（私钥 + 冷热钱包地址）
```

## 4. 部署地址（本次实测）

| 合约 | 链 | 地址 |
|---|---|---|
| TestToken | Sepolia | `0x917e87Be1e5FB3428381b18eec82CD8B08a48627` |
| ColdSwitchReactive | Lasna | `0x4cb06EB11CA96A34e8dC0B642C8b383eD2B8817e` |
| Guardian | Sepolia | `0x9857185DF47156fde884c18AfD568278B764DDEA` |

热钱包 `0x9750Af…B988` / 冷钱包 `0xA0b760…3D63` / Sepolia Proxy `0xAa14d9Cd…D23b4`。

## 5. 三笔证据交易（已验证）

| 环节 | 链 | 交易哈希 | 说明 |
|---|---|---|---|
| ① 源链事件 | Sepolia | [`0x7368eb7e…22df2`](https://sepolia.etherscan.io/tx/0x7368eb7e99febd1fb7b565d359b755eed0dc5ad3b8b6b7fe3dc2950a56522df2) | 热钱包转出 60 TEST 到冷钱包，`topic1` = 热钱包 |
| ② Reactive `react()` | Lasna | [`0x8cbb2dc5…e35687`](https://lasna.reactscan.net/tx/0x8cbb2dc5452f86421658af7b3b3793bc5076c33aae0ca8e05afab5a75ae35687) | `Watched` 事件的 data 里带着源链 txHash `0x7368eb7e…`，证明因果 |
| ③ 目标链回调 | Sepolia | [`0x2266055a…ca77d7`](https://sepolia.etherscan.io/tx/0x2266055a91d72c2a4ea3b3e97fa328f5ca6f2944b80c9f76296bf40032ca77d7) | `GuardianSwept`，把授权额度内资产搬到冷钱包 |

**状态核验**：`remaining` 5→4、`sweptTotal` = 60 TEST、`lastReactBlock` = 9508427、`sweepCount` = 1、冷钱包余额 500→560 TEST、`debt` = 0。

## 6. 部署步骤（实测可行）

> ⚠️ **关键坑**：`forge script --broadcast` 在 publicnode 上会因 `eth_estimateGas` 低估而 OOG（实测 gasUsed==gasLimit）。部署合约改用 `cast send --create` 并**显式给 gasLimit**，先 `cast estimate --create` 实测。本仓库的 `script/deploy.sh` 是早期的 forge script 版本，已知会踩坑，以本节命令为准。

```bash
set -a; source .env; set +a

# ① TestToken（实测 gas 3,249,736，给 4M）
cast send --create $(forge inspect TestToken bytecode) \
  --rpc-url $SEPOLIA_RPC_URL --private-key $PRIVATE_KEY --gas-limit 4000000
#   把 contractAddress 填进 TOKEN_ADDR

# ② ColdSwitchReactive（构造参数 8 个，实测 864k，给 2M）
ARGS=$(cast abi-encode "constructor(uint256,address,address,uint256,uint256,uint256,uint256,uint256)" $ORIGIN_CHAIN_ID $TOKEN_ADDR $HOT_WALLET $DEST_CHAIN_ID $THRESHOLD $MAX_SINGLE $MAX_TOTAL $LIMIT)
BC=$(forge inspect ColdSwitchReactive bytecode)
cast send --create "${BC}${ARGS#0x}" --rpc-url $LASNA_RPC_URL --private-key $PRIVATE_KEY \
  --gas-limit 2000000 --value "${REACTIVE_FUND}ether"
#   把 contractAddress 填进 REACTIVE_ADDR

# ③ Guardian（构造参数 5 个，实测 3.4M，给 5M）
ARGS=$(cast abi-encode "constructor(address,address,address,address,address)" $CALLBACK_PROXY $REACTIVE_ADDR $TOKEN_ADDR $HOT_WALLET $COLD_WALLET)
BC=$(forge inspect Guardian bytecode)
cast send --create "${BC}${ARGS#0x}" --rpc-url $SEPOLIA_RPC_URL --private-key $PRIVATE_KEY \
  --gas-limit 5000000 --value "${GUARDIAN_FUND}ether"
#   把 contractAddress 填进 GUARDIAN_ADDR

# ④ 绑定回调地址（Lasna）
cast send $REACTIVE_ADDR "setRecipient(address)" $GUARDIAN_ADDR --rpc-url $LASNA_RPC_URL --private-key $PRIVATE_KEY

# ⑤ 热钱包授权 Guardian（有限额度 MAX_TOTAL）
cast send $TOKEN_ADDR "approve(address,uint256)" $GUARDIAN_ADDR $MAX_TOTAL --rpc-url $SEPOLIA_RPC_URL --private-key $HOT_WALLET_PRIVATE_KEY

# ⑥ 触发异常转出
cast send $TOKEN_ADDR "transfer(address,uint256)" $COLD_WALLET $TRIGGER_AMOUNT --rpc-url $SEPOLIA_RPC_URL --private-key $HOT_WALLET_PRIVATE_KEY
```

> 部署顺序不能反：Guardian 构造函数需要 Reactive 地址，Reactive 的 `recipient` 又要在 Guardian 部署后回填。

## 7. 运行与验证

```bash
# 查 Guardian 是否执行了 sweep
cast call $GUARDIAN_ADDR "sweepCount()(uint256)" --rpc-url $SEPOLIA_RPC_URL

# 查 Reactive 状态
cast call $REACTIVE_ADDR "remaining()(uint256)" --rpc-url $LASNA_RPC_URL
cast call $REACTIVE_ADDR "sweptTotal()(uint256)" --rpc-url $LASNA_RPC_URL

# 查 Reactive 是否欠费（应为 0）
cast call 0x8888888888888888888888888888888888888888 "debt(address)(uint256)" $REACTIVE_ADDR --rpc-url $LASNA_RPC_URL
```

## 8. 测试

```bash
forge test -vv
```

11 个用例覆盖：构造订阅、onlySystem、正常触发、阈值/来源/重放/单次上限拦截、次数上限自动退订、完整链路搬资产、冒充回调被拒、伪造 sender 被拒。

## 9. AI 使用声明

- 使用工具：Claude Code（WorkBuddy）
- AI 生成部分：合约骨架、部署脚本、测试用例、README 初稿
- 人工验证：`forge test` 11/11 通过；逐行 review 确认 Omni 合规（`react()` 加 `onlySystem`、回调用 `requestCallbackV_1_0`、无 `vm` 修饰符、无 `emit Callback`）；Sepolia / Lasna 测试网三笔真实交易验证链路（见第 5 节）
