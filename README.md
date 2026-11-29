# Reactive ColdSwitch

> 热钱包发生异常大额转出时，由 Reactive Network 在链上自动判断，并立刻把剩余资产切到冷钱包、发出告警——不用自己跑 7×24 盯链的机器人。

- **赛道**：2 · Set It and Forget It（个人自动化）
- **场景**：场景手册 2 · 钱包守护
- **网络**：源链 / 目标链 Ethereum Sepolia，Reactive 侧 Lasna（均为测试网）
- **状态**：D8 骨架完成，`forge test` 11/11 通过；链上部署证据待补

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
cp .env.example .env    # 填入你自己的测试网参数
```

## 4. 部署（按顺序，勿乱）

```bash
set -a; source .env; set +a

# ① 源链部署测试代币
forge script script/Deploy.s.sol:DeployToken --rpc-url $SEPOLIA_RPC_URL --broadcast
#   把输出的 TOKEN_ADDR 填进 .env

# ② Lasna 部署 Reactive（带 lREACT 预付款，避免 debt>0 静默停摆）
forge script script/Deploy.s.sol:DeployReactive --rpc-url $LASNA_RPC_URL --broadcast
#   把 REACTIVE_ADDR 填进 .env

# ③ 目标链部署 Guardian（构造参数锁定 Reactive / Token / 热钱包 / 冷钱包）
forge script script/Deploy.s.sol:DeployGuardian --rpc-url $SEPOLIA_RPC_URL --broadcast
#   把 GUARDIAN_ADDR 填进 .env

# ④ 回 Lasna 绑定回调地址
forge script script/Deploy.s.sol:SetRecipient --rpc-url $LASNA_RPC_URL --broadcast

# ⑤ 热钱包给 Guardian 有限授权（用 HOT_WALLET 的私钥）
forge script script/Deploy.s.sol:ApproveGuardian --rpc-url $SEPOLIA_RPC_URL --broadcast
```

> ⚠️ 部署顺序不能反：Guardian 构造函数需要 Reactive 地址，Reactive 的 `recipient` 又要在 Guardian 部署后回填。另外公开 RPC 的 gas 估算可能偏低导致 OOG，必要时用 `cast send --create --gas-limit` 显式给 gasLimit（本项目踩过这个坑）。

## 5. 运行与验证

```bash
# 模拟异常转出（热钱包转出一笔超过阈值的代币）
forge script script/Deploy.s.sol:Trigger --rpc-url $SEPOLIA_RPC_URL --broadcast

# 查 Guardian 是否执行了 sweep
cast call $GUARDIAN_ADDR "sweepCount()(uint256)" --rpc-url $SEPOLIA_RPC_URL

# 查 Reactive 是否欠费（应为 0）
cast call 0x8888888888888888888888888888888888888888 "debt(address)(uint256)" $REACTIVE_ADDR --rpc-url $LASNA_RPC_URL | cast to-dec
```

三笔证据交易（源链事件 / Lasna `react()` / 目标链 `GuardianSwept`）待链上部署后填入：`docs/architecture.md`。

## 6. 测试

```bash
forge test -vv
```

11 个用例覆盖：构造订阅、onlySystem、正常触发、阈值/来源/重放/单次上限拦截、次数上限自动退订、完整链路搬资产、冒充回调被拒、伪造 sender 被拒。

## 7. AI 使用声明

- 使用工具：Claude Code（WorkBuddy）
- AI 生成部分：合约骨架、部署脚本、测试用例、README 初稿
- 人工验证：`forge test` 11/11 通过；逐行 review 确认 Omni 合规（`react()` 加 `onlySystem`、回调用 `requestCallbackV_1_0`、无 `vm` 修饰符、无 `emit Callback`）；链上部署验证待补
