#!/usr/bin/env bash
# 触发异常转出 + 打印三笔证据交易查询命令
set -euo pipefail
set -a; source .env; set +a

echo "=========================================================="
echo "第 6/6 步：热钱包转出 $TRIGGER_AMOUNT wei (>= 阈值 $THRESHOLD)"
echo "=========================================================="
OUT=$(forge script script/Deploy.s.sol:Trigger --rpc-url $SEPOLIA_RPC_URL --broadcast 2>&1)
echo "$OUT" | grep -E "triggered transfer|Contract Address" || true
TX=$(echo "$OUT" | grep -o 'transactionHash 0x[0-9a-fA-F]\{64\}' | tail -1 | awk '{print $2}')
[ -z "$TX" ] && TX=$(echo "$OUT" | grep -o '0x[0-9a-fA-F]\{64\}' | tail -1)
echo "  ① 源链 Transfer 交易: $TX"

echo
echo "等待 Reactive 处理（约 10-30 秒）..."
sleep 20

echo
echo "=========================================================="
echo "查证三笔交易"
echo "=========================================================="
echo "① 源链事件（Sepolia）:"
echo "   https://sepolia.etherscan.io/tx/$TX"
echo
echo "② Reactive react()（Lasna，查最近交易）:"
echo "   https://lasna.reactscan.net/address/$REACTIVE_ADDR"
echo
echo "③ 目标链 GuardianSwept（Sepolia）:"
echo "   cast logs -r \$SEPOLIA_RPC_URL --address $GUARDIAN_ADDR \"GuardianSwept(address,address,address,uint256,uint256)\" --from-block 0"
echo
echo " Guardian sweepCount: $(cast call $GUARDIAN_ADDR 'sweepCount()(uint256)' --rpc-url $SEPOLIA_RPC_URL)"
echo " Reactive remaining:  $(cast call $REACTIVE_ADDR 'remaining()(uint256)' --rpc-url $LASNA_RPC_URL)"
echo " Reactive debt:       $(cast call 0x8888888888888888888888888888888888888888 'debt(address)(uint256)' $REACTIVE_ADDR --rpc-url $LASNA_RPC_URL)"
