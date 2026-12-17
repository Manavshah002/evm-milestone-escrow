// SPDX-License-Identifier: MIT
pragma solidity ^0.8.24;

import {Script} from "forge-std/Script.sol";
import {MilestoneEscrow} from "../src/MilestoneEscrow.sol";

contract DeployMilestoneEscrow is Script {
    function run() external returns (MilestoneEscrow escrow) {
        address owner = vm.envAddress("ESCROW_OWNER");
        vm.startBroadcast();
        escrow = new MilestoneEscrow(owner);
        vm.stopBroadcast();
    }
}
