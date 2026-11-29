#!/usr/bin/env bash
# ColdSwitch 部署流程：逐步执行，自动把上一步的地址回填进 .env
# 用法：bash script/deploy.sh     （全程在仓库根目录执行）
set -euo pipefail
set -a; source .env; set +a

ENV_FILE=.env
GAS_FLAG="--gas-limit 3000000"   # publicnode 估算偏低，部署显式给 gasLimit

save_addr() {   # $1=变量名 $2=地址
  sed -i.bak "s|^$1=.*|$1=$2|" "$ENV_FILE" && rm -f "$ENV_FILE.bak"
  echo "  -> 已写入 $1=$2"
}

line() { echo; echo "=========================================================="; echo "$1"; echo "=========================================================="; }

line "前置检查：余额"
echo "  部署钱包 Sepolia ETH: $(cast balance $HOT_WALLET --rpc-url $SEPOLIA_RPC_URL)"
echo "  部署钱包 Lasna lREACT: $(cast balance $HOT_WALLET --rpc-url $LASNA_RPC_URL)"

# ---------- 第 1 步 ----------
if [ -z "${TOKEN_ADDR:-}" ]; then
  line "第 1/6 步：源链部署 TestToken（Sepolia）"
  OUT=$(forge script script/Deploy.s.sol:DeployToken --rpc-url $SEPOLIA_RPC_URL --broadcast 2>&1)
  echo "$OUT" | grep -E "TOKEN_ADDR=|Contract Address"
  ADDR=$(echo "$OUT" | grep -o 'TOKEN_ADDR=0x[0-9a-fA-F]\{40\}' | tail -1 | cut -d= -f2)
  [ -z "$ADDR" ] && { echo "解析地址失败，请从上面输出手动填 TOKEN_ADDR"; echo "$OUT"; exit 1; }
  save_addr TOKEN_ADDR "$ADDR"
else
  line "第 1/6 步：跳过（TOKEN_ADDR 已存在 = $TOKEN_ADDR）"
fi
set -a; source .env; set +a

# ---------- 第 2 步 ----------
if [ -z "${REACTIVE_ADDR:-}" ]; then
  line "第 2/6 步：Lasna 部署 ColdSwitchReactive（带 $REACTIVE_FUND lREACT 预付款）"
  OUT=$(forge script script/Deploy.s.sol:DeployReactive --rpc-url $LASNA_RPC_URL --broadcast 2>&1)
  echo "$OUT" | grep -E "REACTIVE_ADDR=|Contract Address"
  ADDR=$(echo "$OUT" | grep -o 'REACTIVE_ADDR=0x[0-9a-fA-F]\{40\}' | tail -1 | cut -d= -f2)
  [ -z "$ADDR" ] && { echo "解析地址失败，请手动填 REACTIVE_ADDR"; echo "$OUT"; exit 1; }
  save_addr REACTIVE_ADDR "$ADDR"
else
  line "第 2/6 步：跳过（REACTIVE_ADDR 已存在 = $REACTIVE_ADDR）"
fi
set -a; source .env; set +a

# ---------- 第 3 步 ----------
if [ -z "${GUARDIAN_ADDR:-}" ]; then
  line "第 3/6 步：Sepolia 部署 Guardian（锁定 reactive/token/hot/cold，带 ETH）"
  OUT=$(forge script script/Deploy.s.sol:DeployGuardian --rpc-url $SEPOLIA_RPC_URL --broadcast 2>&1)
  echo "$OUT" | grep -E "GUARDIAN_ADDR=|Contract Address"
  ADDR=$(echo "$OUT" | grep -o 'GUARDIAN_ADDR=0x[0-9a-fA-F]\{40\}' | tail -1 | cut -d= -f2)
  [ -z "$ADDR" ] && { echo "解析地址失败，请手动填 GUARDIAN_ADDR"; echo "$OUT"; exit 1; }
  save_addr GUARDIAN_ADDR "$ADDR"
else
  line "第 3/6 步：跳过（GUARDIAN_ADDR 已存在 = $GUARDIAN_ADDR）"
fi
set -a; source .env; set +a

# ---------- 第 4 步 ----------
line "第 4/6 步：Lasna 绑定回调地址 setRecipient"
forge script script/Deploy.s.sol:SetRecipient --rpc-url $LASNA_RPC_URL --broadcast 2>&1 | tail -8

# ---------- 第 5 步 ----------
line "第 5/6 步：Sepolia 热钱包 approve Guardian $MAX_TOTAL"
forge script script/Deploy.s.sol:ApproveGuardian --rpc-url $SEPOLIA_RPC_URL --broadcast 2>&1 | tail -8

line "部署完成。现在执行第 6 步触发：bash script/trigger.sh"
