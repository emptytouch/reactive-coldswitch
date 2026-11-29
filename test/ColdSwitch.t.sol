// SPDX-License-Identifier: MIT
pragma solidity ^0.8.29;

import { Test, Vm } from "forge-std/Test.sol";
import { IReactive } from "@reactive/src/interfaces/IReactive.sol";
import { IPayable } from "@reactive/src/interfaces/IPayable.sol";
import { ISystemContract } from "@reactive/src/interfaces/ISystemContract.sol";
import { TestToken } from "../src/TestToken.sol";
import { ColdSwitchReactive } from "../src/ColdSwitchReactive.sol";
import { Guardian } from "../src/Guardian.sol";

/// @dev 本地模拟 Reactive 系统合约 0x8888…：记录订阅 / 退订 / 回调请求
contract MockSystem {
    struct Sub { uint256 chainId; address contract_; uint256 topic0; uint256 topic1; }
    Sub[] public subs;
    uint256 public unsubscribeCount;
    ISystemContract.CallbackConfiguration_V_1_0[] public requests;

    function subscribe(uint256 c, address a, uint256 t0, uint256 t1, uint256, uint256) external {
        subs.push(Sub(c, a, t0, t1));
    }
    function unsubscribe(uint256, address, uint256, uint256, uint256, uint256) external {
        unsubscribeCount++;
    }
    function requestCallbackV_1_0(ISystemContract.CallbackConfiguration_V_1_0 memory cfg) external {
        requests.push(cfg);
    }
    function debt(address) external pure returns (uint256) { return 0; }
    function requestCount() external view returns (uint256) { return requests.length; }
    function lastRequest() external view returns (ISystemContract.CallbackConfiguration_V_1_0 memory) {
        return requests[requests.length - 1];
    }
    receive() external payable {}
}

/// @dev 本地模拟 Callback Proxy：把 payload 第一个 address 参数注入成真实 reactive 地址
contract MockProxy {
    function debt(address) external pure returns (uint256) { return 0; }
    receive() external payable {}
    function deliver(address recipient, address reactive, bytes memory payload) external returns (bool ok, bytes memory ret) {
        assembly { mstore(add(payload, 36), reactive) }
        (ok, ret) = recipient.call(payload);
    }
}

contract ColdSwitchTest is Test {
    uint256 constant ORIGIN_CHAIN = 11155111;
    uint256 constant DEST_CHAIN = 11155111;
    uint256 constant THRESHOLD = 50 ether;
    uint256 constant MAX_SINGLE = 100 ether;
    uint256 constant MAX_TOTAL = 500 ether;
    uint256 constant LIMIT = 2;

    address constant HOT = address(0xA11CE);
    address constant COLD = address(0xB0B);
    address constant EVE = address(0xEEEE);
    uint256 constant TOPIC0 = uint256(keccak256("Transfer(address,address,uint256)"));

    MockSystem system;
    MockProxy proxy;
    TestToken token;
    ColdSwitchReactive reactive;
    Guardian guardian;

    function setUp() public {
        MockSystem impl = new MockSystem();
        vm.etch(0x8888888888888888888888888888888888888888, address(impl).code);
        system = MockSystem(payable(0x8888888888888888888888888888888888888888));
        proxy = new MockProxy();

        // 部署代币并给热钱包准备金
        token = new TestToken();
        vm.prank(address(this));
        token.transfer(HOT, 1000 ether);

        // 部署 Reactive（先），Guardian（后，锁定 reactive 地址）
        reactive = new ColdSwitchReactive{ value: 1 ether }(
            ORIGIN_CHAIN, address(token), HOT, DEST_CHAIN, THRESHOLD, MAX_SINGLE, MAX_TOTAL, LIMIT
        );
        guardian = new Guardian{ value: 0.1 ether }(
            IPayable(payable(address(proxy))), address(reactive), address(token), HOT, COLD
        );
        reactive.setRecipient(address(guardian));

        // 热钱包给 Guardian 有限授权
        vm.prank(HOT);
        token.approve(address(guardian), MAX_TOTAL);
    }

    function _log(uint256 value_, uint256 txHash_, uint256 logIndex_) internal view returns (IReactive.LogRecord memory l) {
        l.chainId = ORIGIN_CHAIN;
        l.contractAddress = address(token);
        l.topic0 = TOPIC0;
        l.topic1 = uint256(uint160(HOT));
        l.data = abi.encode(value_);
        l.opCode = 3;
        l.txHash = txHash_;
        l.logIndex = logIndex_;
        l.blockNumber = 1;
    }

    // ① 构造函数完成订阅，且六参数里的 topic1 = 热钱包
    function test_subscribedInConstructor() public view {
        (uint256 c, address a, uint256 t0, uint256 t1) = system.subs(0);
        assertEq(c, ORIGIN_CHAIN);
        assertEq(a, address(token));
        assertEq(t0, TOPIC0);
        assertEq(t1, uint256(uint160(HOT)));
    }

    // ② react() 只能由系统合约调用
    function test_reactOnlySystem() public {
        vm.expectRevert();
        reactive.react(_log(60 ether, 1, 0));
    }

    // ③ 正常：大额转出触发回调
    function test_largeTransferTriggersCallback() public {
        vm.prank(address(system));
        reactive.react(_log(60 ether, 0xabc, 0));
        assertEq(system.requestCount(), 1);
        ISystemContract.CallbackConfiguration_V_1_0 memory r = system.lastRequest();
        assertEq(r.recipient, address(guardian));
        assertEq(r.chainId, DEST_CHAIN);
    }

    // ④ 拦截：低于阈值不触发
    function test_belowThresholdIgnored() public {
        vm.prank(address(system));
        reactive.react(_log(10 ether, 1, 0));
        assertEq(system.requestCount(), 0);
    }

    // ⑤ 拦截：非热钱包的转出不触发
    function test_otherSenderIgnored() public {
        IReactive.LogRecord memory l = _log(60 ether, 2, 0);
        l.topic1 = uint256(uint160(EVE));
        vm.prank(address(system));
        reactive.react(l);
        assertEq(system.requestCount(), 0);
    }

    // ⑥ 拦截：幂等——同一 (txHash, logIndex) 只处理一次
    function test_replayIgnored() public {
        vm.startPrank(address(system));
        reactive.react(_log(60 ether, 3, 0));
        reactive.react(_log(60 ether, 3, 0));
        vm.stopPrank();
        assertEq(system.requestCount(), 1);
    }

    // ⑦ 拦截：单次超过 maxSingle 不触发
    function test_aboveMaxSingleIgnored() public {
        vm.prank(address(system));
        reactive.react(_log(150 ether, 4, 0));
        assertEq(system.requestCount(), 0);
    }

    // ⑧ 次数上限：达到 LIMIT 后自动退订
    function test_limitReachedUnsubscribes() public {
        vm.startPrank(address(system));
        reactive.react(_log(60 ether, 5, 0));
        reactive.react(_log(60 ether, 6, 0));
        reactive.react(_log(60 ether, 7, 0)); // 第三次 remaining=0，return
        vm.stopPrank();
        assertEq(system.requestCount(), LIMIT);
        assertEq(system.unsubscribeCount(), 1);
        assertEq(reactive.remaining(), 0);
    }

    // ⑨ 完整链路：react() 请求回调 → Proxy 投递 → Guardian 把热钱包余额搬到冷钱包
    function test_fullLoop_sweepsToColdWallet() public {
        vm.prank(address(system));
        reactive.react(_log(60 ether, 0xabc, 0));
        ISystemContract.CallbackConfiguration_V_1_0 memory r = system.lastRequest();

        uint256 hotBefore = token.balanceOf(HOT); // 1000 ether
        (bool ok,) = proxy.deliver(address(guardian), address(reactive), r.payload);
        assertTrue(ok);
        // 只搬授权额度（500 ether），尊重「有限授权」边界；热钱包剩余 500 ether
        assertEq(token.balanceOf(COLD), MAX_TOTAL);
        assertEq(token.balanceOf(HOT), hotBefore - MAX_TOTAL);
        assertEq(guardian.sweepCount(), 1);
    }

    // ⑩ 冒充回调：普通 EOA 直调被拒
    function test_impersonatedCallbackReverted() public {
        bytes memory payload = abi.encodeWithSignature(
            "onSweep(address,uint256,uint256)", address(reactive), uint256(1), uint256(60 ether)
        );
        (bool ok,) = address(guardian).call(payload);
        assertFalse(ok);
        assertEq(guardian.sweepCount(), 0);
    }

    // ⑪ 伪造 reactive 地址：payload 注入的地址不对，被 onlyCallbackSender 挡下
    function test_wrongCallbackSenderReverted() public {
        bytes memory payload = abi.encodeWithSignature(
            "onSweep(address,uint256,uint256)", address(0), uint256(1), uint256(60 ether)
        );
        (bool ok,) = proxy.deliver(address(guardian), address(EVE), payload);
        assertFalse(ok);
        assertEq(guardian.sweepCount(), 0);
    }
}
