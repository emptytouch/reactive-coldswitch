// SPDX-License-Identifier: MIT
pragma solidity ^0.8.29;

import { Script, console } from "forge-std/Script.sol";
import { IPayable } from "@reactive/src/interfaces/IPayable.sol";
import { TestToken } from "../src/TestToken.sol";
import { ColdSwitchReactive } from "../src/ColdSwitchReactive.sol";
import { Guardian } from "../src/Guardian.sol";

/// 第 1 步：源链部署测试代币
///   forge script script/Deploy.s.sol:DeployToken --rpc-url $SEPOLIA_RPC_URL --broadcast
contract DeployToken is Script {
    function run() external {
        vm.startBroadcast(vm.envUint("PRIVATE_KEY"));
        TestToken t = new TestToken();
        vm.stopBroadcast();
        console.log("TOKEN_ADDR=", address(t));
    }
}

/// 第 2 步：Lasna 部署 Reactive 合约（带 lREACT 预付款）
///   forge script script/Deploy.s.sol:DeployReactive --rpc-url $LASNA_RPC_URL --broadcast
contract DeployReactive is Script {
    function run() external {
        uint256 originChain = vm.envUint("ORIGIN_CHAIN_ID");
        address token = vm.envAddress("TOKEN_ADDR");
        address hot = vm.envAddress("HOT_WALLET");
        uint256 destChain = vm.envUint("DEST_CHAIN_ID");
        uint256 threshold = vm.envUint("THRESHOLD");
        uint256 maxSingle = vm.envUint("MAX_SINGLE");
        uint256 maxTotal = vm.envUint("MAX_TOTAL");
        uint256 limit = vm.envUint("LIMIT");
        uint256 fund = vm.envOr("REACTIVE_FUND", uint256(0.5 ether));

        vm.startBroadcast(vm.envUint("PRIVATE_KEY"));
        ColdSwitchReactive r = new ColdSwitchReactive{ value: fund }(
            originChain, token, hot, destChain, threshold, maxSingle, maxTotal, limit
        );
        vm.stopBroadcast();
        console.log("REACTIVE_ADDR=", address(r));
    }
}

/// 第 3 步：目标链部署 Guardian（构造参数锁定 Reactive / Token / 热钱包 / 冷钱包，带 ETH 付回调 gas）
///   forge script script/Deploy.s.sol:DeployGuardian --rpc-url $SEPOLIA_RPC_URL --broadcast
contract DeployGuardian is Script {
    function run() external {
        address proxy = vm.envAddress("CALLBACK_PROXY");
        address reactiveAddr = vm.envAddress("REACTIVE_ADDR");
        address token = vm.envAddress("TOKEN_ADDR");
        address hot = vm.envAddress("HOT_WALLET");
        address cold = vm.envAddress("COLD_WALLET");
        uint256 fund = vm.envOr("GUARDIAN_FUND", uint256(0.02 ether));

        vm.startBroadcast(vm.envUint("PRIVATE_KEY"));
        Guardian g = new Guardian{ value: fund }(
            IPayable(payable(proxy)), reactiveAddr, token, hot, cold
        );
        vm.stopBroadcast();
        console.log("GUARDIAN_ADDR=", address(g));
    }
}

/// 第 4 步：Lasna 上把 Guardian 地址告诉 Reactive 合约
///   forge script script/Deploy.s.sol:SetRecipient --rpc-url $LASNA_RPC_URL --broadcast
contract SetRecipient is Script {
    function run() external {
        vm.startBroadcast(vm.envUint("PRIVATE_KEY"));
        ColdSwitchReactive(payable(vm.envAddress("REACTIVE_ADDR")))
            .setRecipient(vm.envAddress("GUARDIAN_ADDR"));
        vm.stopBroadcast();
        console.log("recipient set");
    }
}

/// 第 5 步：热钱包给 Guardian 授权有限额度（否则 transferFrom 失败）
///   forge script script/Deploy.s.sol:ApproveGuardian --rpc-url $SEPOLIA_RPC_URL --broadcast
///   注意：需以 HOT_WALLET 的私钥执行，PRIVATE_KEY 换成热钱包私钥
contract ApproveGuardian is Script {
    function run() external {
        address token = vm.envAddress("TOKEN_ADDR");
        address guardian = vm.envAddress("GUARDIAN_ADDR");
        uint256 allowanceAmount = vm.envUint("MAX_TOTAL");
        vm.startBroadcast(vm.envUint("HOT_WALLET_PRIVATE_KEY"));
        TestToken(token).approve(guardian, allowanceAmount);
        vm.stopBroadcast();
        console.log("approved", allowanceAmount);
    }
}

/// 第 6 步：触发——热钱包转出一笔超过阈值的代币（模拟异常转出）
///   forge script script/Deploy.s.sol:Trigger --rpc-url $SEPOLIA_RPC_URL --broadcast
contract Trigger is Script {
    function run() external {
        address token = vm.envAddress("TOKEN_ADDR");
        address to = vm.envAddress("COLD_WALLET");
        uint256 amount = vm.envOr("TRIGGER_AMOUNT", uint256(60 ether));
        vm.startBroadcast(vm.envUint("HOT_WALLET_PRIVATE_KEY"));
        TestToken(token).transfer(to, amount);
        vm.stopBroadcast();
        console.log("triggered transfer", amount);
    }
}
