// SPDX-License-Identifier: MIT
pragma solidity ^0.8.29;

import { IPayable } from "@reactive/src/interfaces/IPayable.sol";
import { AbstractCallback } from "@reactive/src/base/AbstractCallback.sol";

interface ITestTokenMin {
    function balanceOf(address account) external view returns (uint256);
    function allowance(address owner, address spender) external view returns (uint256);
    function transferFrom(address from, address to, uint256 amount) external returns (bool);
}

/// @title Guardian — 目标链回调合约（部署在 Sepolia）
/// @notice 收到 ColdSwitchReactive 的回调后，把热钱包剩余代币搬到**写死的冷钱包**并告警。
/// @dev    两道权限缺一不可：
///         1. onlyServiceProvider  — msg.sender 必须是本链 Callback Proxy；
///         2. onlyCallbackSender   — payload 注入的 reactive 地址必须等于构造时锁定的那个。
///         目标地址 COLD_WALLET 是 immutable，不接受回调参数传入，杜绝「任意地址转账」后门。
///         热钱包须事先 approve 给本合约一个**有限额度**；本合约没有向任意地址转账的函数。
contract Guardian is AbstractCallback {
    event GuardianSwept(
        address indexed reactive,
        address indexed hotWallet,
        address indexed coldWallet,
        uint256 value,
        uint256 timestamp
    );

    address public immutable COLD_WALLET;
    address public immutable HOT_WALLET;
    address public immutable TOKEN;
    uint256 public sweepCount;
    uint256 public lastValue;
    uint256 public lastOriginTxHash;

    /// @param proxy_       本链 Callback Proxy 地址（见 README / cheatsheet）
    /// @param reactive_    允许给本合约发回调的 Reactive 合约地址（部署顺序：先 Reactive 后本合约）
    /// @param token_       被守护的 ERC-20 地址
    /// @param hotWallet_   被监控的热钱包
    /// @param coldWallet_  资产只能搬到这里（写死）
    constructor(
        IPayable proxy_,
        address reactive_,
        address token_,
        address hotWallet_,
        address coldWallet_
    ) payable AbstractCallback(proxy_, reactive_) {
        require(coldWallet_ != address(0) && hotWallet_ != address(0), "zero addr");
        TOKEN = token_;
        HOT_WALLET = hotWallet_;
        COLD_WALLET = coldWallet_;
    }

    /// @notice 被 Callback Proxy 调用。第一个参数由网络注入（payload 里的 address(0) 会被替换）。
    /// @param reactive_     网络注入的调用方 Reactive 地址
    /// @param originTxHash_ 源链事件交易哈希（去重 / 溯源）
    /// @param value_        触发本次守护的转出金额（仅用于记录，不是要搬的额度）
    function onSweep(address reactive_, uint256 originTxHash_, uint256 value_)
        external
        onlyServiceProvider
        onlyCallbackSender(reactive_)
    {
        // 目标写死：只能把热钱包里的资产搬到 COLD_WALLET
        // 额度 = min(热钱包余额, 热钱包授权给本合约的额度)——尊重「有限授权」安全边界
        ITestTokenMin t = ITestTokenMin(TOKEN);
        uint256 balance = t.balanceOf(HOT_WALLET);
        uint256 allowed = t.allowance(HOT_WALLET, address(this));
        uint256 amount = balance < allowed ? balance : allowed;
        require(amount > 0, "nothing to sweep");
        require(t.transferFrom(HOT_WALLET, COLD_WALLET, amount), "sweep failed");

        sweepCount += 1;
        lastValue = value_;
        lastOriginTxHash = originTxHash_;
        emit GuardianSwept(reactive_, HOT_WALLET, COLD_WALLET, amount, block.timestamp);
    }
}
