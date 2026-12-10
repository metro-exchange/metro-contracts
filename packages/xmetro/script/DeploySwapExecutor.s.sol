// SPDX-License-Identifier: MIT
pragma solidity 0.8.38;

import {Script} from "forge-std/Script.sol";
import {console2} from "forge-std/console2.sol";

import {SwapExecutor} from "@metro/swap/src/SwapExecutor.sol";

contract DeploySwapExecutor is Script {
    function run() external returns (address) {
        require(block.chainid == vm.envUint("EXPECTED_CHAIN_ID"), "DeploySwapExecutor: wrong chainId");
        address owner = vm.envAddress("SWAP_EXECUTOR_OWNER");
        address routerV2 = vm.envOr("SWAP_EXECUTOR_ROUTER_V2", address(0));
        address oneInchRouter = vm.envOr("SWAP_EXECUTOR_ONEINCH_ROUTER", address(0));
        uint256 deployerPk = vm.envOr("DEPLOYER_PRIVATE_KEY", uint256(0));

        if (deployerPk != 0) vm.startBroadcast(deployerPk);
        else vm.startBroadcast(vm.envAddress("DEPLOYER_ADDRESS"));
        SwapExecutor executor = new SwapExecutor(owner, routerV2, oneInchRouter);
        vm.stopBroadcast();

        string memory dir = string.concat("deployments/", vm.toString(block.chainid));
        vm.createDir(dir, true);
        string memory obj = "swapExecutor";
        vm.serializeUint(obj, "chainId", block.chainid);
        vm.serializeAddress(obj, "swapExecutor", address(executor));
        vm.serializeBytes32(obj, "swapExecutorCodehash", address(executor).codehash);
        vm.serializeAddress(obj, "owner", owner);
        vm.serializeAddress(obj, "routerV2", routerV2);
        string memory json = vm.serializeAddress(obj, "oneInchRouter", oneInchRouter);
        vm.writeJson(json, string.concat(dir, "/swap-executor.json"));

        console2.log("SwapExecutor", address(executor));
        console2.log("Owner, per consumer: SwapExecutor.setCaller(consumer, true)");
        return address(executor);
    }
}
