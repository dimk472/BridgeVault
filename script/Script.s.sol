// SPDX-License-Identifier: UNLICENSED
pragma solidity ^0.8.13;

import {Script} from "forge-std/Script.sol";
import {BridgeVault} from "../src/BridgeVault.sol";

contract BridgeVaultScript is Script {
    BridgeVault public vault;

    function setUp() public {}

    function run() public {
        vm.startBroadcast();

        vault = new BridgeVault();

        vm.stopBroadcast();
    }
}
