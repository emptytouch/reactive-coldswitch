// SPDX-License-Identifier: MIT
pragma solidity ^0.8.29;

import { IReactive } from "@reactive/src/interfaces/IReactive.sol";
import { ISystemContract } from "@reactive/src/interfaces/ISystemContract.sol";
import { AbstractReactive } from "@reactive/src/base/AbstractReactive.sol";

/// @title ColdSwitchReactive — 部署在 Lasna 的 Reactive 合约
/// @notice 订阅热钱包的 ERC-20 Transfer，单笔转出超过阈值就请求目标链 Guardian 把剩余资产搬到冷钱包。
/// @dev    Omni 写法（2026-10-28 后）：
///         1. 通过 SYSTEM（0x8888…8888）订阅 / 退订 / 请求回调；
///         2. react() 必须 onlySystem；
///         3. 回调用 requestCallbackV_1_0；
///         4. payload 第一个参数是 address(0) 占位，Proxy 会替换成本合约地址供目标链鉴权。
///         过滤一律用 return，不用 revert（revert 照样收费）。
contract ColdSwitchReactive is AbstractReactive {
    error NotOwner();
    error ZeroAddress();

    event Watched(
        uint256 indexed originChainId,
        uint256 txHash,
        uint256 logIndex,
        uint256 value
    );
    event CallbackRequested(uint256 indexed destChainId, address indexed recipient, uint256 value);

    address public immutable OWNER;
    uint256 public immutable ORIGIN_CHAIN_ID;
    address public immutable TOKEN;
    uint256 public immutable HOT_WALLET_TOPIC; // topic1 = from = 热钱包（uint256）
    uint256 public immutable TOPIC_0;          // Transfer(address,address,uint256)
    uint256 public immutable DEST_CHAIN_ID;
    uint64 public constant CALLBACK_GAS_LIMIT = 1_000_000;

    uint256 public threshold;
    uint256 public maxSingle;
    uint256 public maxTotal;
    uint256 public sweptTotal;
    uint256 public remaining;

    address public recipient;

    uint256 public lastReactBlock;
    mapping(bytes32 => bool) public processed; // key = keccak256(txHash, logIndex)

    modifier onlyOwner() {
        if (msg.sender != OWNER) revert NotOwner();
        _;
    }

    constructor(
        uint256 originChainId_,
        address token_,
        address hotWallet_,
        uint256 destChainId_,
        uint256 threshold_,
        uint256 maxSingle_,
        uint256 maxTotal_,
        uint256 limit_
    ) payable {
        OWNER = msg.sender;
        ORIGIN_CHAIN_ID = originChainId_;
        TOKEN = token_;
        HOT_WALLET_TOPIC = uint256(uint160(hotWallet_));
        TOPIC_0 = uint256(keccak256("Transfer(address,address,uint256)"));
        DEST_CHAIN_ID = destChainId_;
        threshold = threshold_;
        maxSingle = maxSingle_;
        maxTotal = maxTotal_;
        remaining = limit_;

        // 订阅：源链 + 代币地址 + Transfer topic0 + topic1=热钱包 + 忽略 topic2/topic3
        SYSTEM.subscribe(
            ORIGIN_CHAIN_ID,
            TOKEN,
            TOPIC_0,
            HOT_WALLET_TOPIC,
            REACTIVE_IGNORE,
            REACTIVE_IGNORE
        );
    }

    function setRecipient(address recipient_) external onlyOwner {
        if (recipient_ == address(0)) revert ZeroAddress();
        recipient = recipient_;
    }

    /// @notice 充值 + 恢复处理次数（欠费会产生 debt，合约静默停摆）
    function topUp(uint256 limit_) external payable onlyOwner {
        remaining = limit_;
    }

    /// @inheritdoc IReactive
    function react(LogRecord calldata log_) external onlySystem {
        // ① 事件类型：只认 Transfer（防御性，订阅已精确匹配）
        if (log_.topic0 != TOPIC_0) return;
        // ② 来源：只认热钱包的转出
        if (log_.topic1 != HOT_WALLET_TOPIC) return;
        // ③ 次数：耗尽则退订后停摆
        if (remaining == 0) return;
        // ④ 幂等：同一 (txHash, logIndex) 只处理一次
        bytes32 key = keccak256(abi.encodePacked(log_.txHash, log_.logIndex));
        if (processed[key]) return;

        // ⑤ 解码金额（Transfer 的 value 是非 indexed，在 data 里）
        uint256 value = log_.data.length >= 32 ? abi.decode(log_.data, (uint256)) : 0;
        // ⑥ 阈值 + 单次上限 + 累计上限（全部 return，不 revert）
        if (value < threshold) return;
        if (value > maxSingle) return;
        if (sweptTotal + value > maxTotal) return;
        if (recipient == address(0)) return;

        processed[key] = true;
        sweptTotal += value;
        lastReactBlock = block.number;
        emit Watched(log_.chainId, log_.txHash, log_.logIndex, value);

        remaining -= 1;
        if (remaining == 0) {
            SYSTEM.unsubscribe(
                ORIGIN_CHAIN_ID,
                TOKEN,
                TOPIC_0,
                HOT_WALLET_TOPIC,
                REACTIVE_IGNORE,
                REACTIVE_IGNORE
            );
        }

        // payload 首参 address(0) 占位 → Proxy 注入本合约地址；originTxHash 供目标链溯源
        bytes memory payload = abi.encodeWithSignature(
            "onSweep(address,uint256,uint256)", address(0), log_.txHash, value
        );
        emit CallbackRequested(DEST_CHAIN_ID, recipient, value);
        SYSTEM.requestCallbackV_1_0(
            ISystemContract.CallbackConfiguration_V_1_0({
                chainId: DEST_CHAIN_ID,
                recipient: recipient,
                gasLimit: CALLBACK_GAS_LIMIT,
                payload: payload
            })
        );
    }
}
