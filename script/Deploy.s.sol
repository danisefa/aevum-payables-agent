// SPDX-License-Identifier: MIT
pragma solidity ^0.8.24;

import "forge-std/Script.sol";
import "../src/PayablesAgent.sol";

/// @notice Deploys PayablesAgent to QDay Aevum testnet (chain 44005).
/// The tUSD8 address is a fixed, verified constant (see README / config.js).
contract Deploy is Script {
    address internal constant TUSD8 = 0x456569838f1d43009A91ebA4263147Afd7233483;

    function run() external {
        vm.startBroadcast();
        PayablesAgent agent = new PayablesAgent(TUSD8);
        vm.stopBroadcast();
        console.log("PayablesAgent deployed at:", address(agent));
        console.log("token (tUSD8):", TUSD8);
    }
}
