// SPDX-License-Identifier: MIT
pragma solidity ^0.8.26;

import {Script, console} from "forge-std/Script.sol";
import {CheckoutRouter} from "../src/CheckoutRouter.sol";
import {AgentMandate} from "../src/AgentMandate.sol";

/// @notice Deploys the router and the mandate registry and binds them to each other.
///
/// Environment:
///   OWNER           address that administers the router (required)
///   FEE_RECIPIENT   address that receives protocol fees (required)
///   FEE_BPS         protocol fee in basis points, at most 500 (default 100)
///   REFUND_WINDOW   refund window in seconds, at most 30 days (default 86400)
///
/// If the broadcasting account is the owner, the registry is bound in the same run. Otherwise the
/// owner must call `setMandate` on the router afterwards; the script prints a reminder.
contract Deploy is Script {
    function run() external returns (CheckoutRouter router, AgentMandate mandate) {
        address owner = vm.envAddress("OWNER");
        address feeRecipient = vm.envAddress("FEE_RECIPIENT");
        uint16 feeBps = uint16(vm.envOr("FEE_BPS", uint256(100)));
        uint64 refundWindow = uint64(vm.envOr("REFUND_WINDOW", uint256(1 days)));

        vm.startBroadcast();
        (, address sender,) = vm.readCallers();
        (router, mandate) = _deploy(owner, feeRecipient, feeBps, refundWindow, sender == owner);
        vm.stopBroadcast();

        console.log("CheckoutRouter:", address(router));
        console.log("AgentMandate:  ", address(mandate));
        if (sender != owner) {
            console.log("Next step: the owner must call router.setMandate(mandate).");
        }
    }

    function _deploy(
        address owner,
        address feeRecipient,
        uint16 feeBps,
        uint64 refundWindow,
        bool bindNow
    ) internal returns (CheckoutRouter router, AgentMandate mandate) {
        router = new CheckoutRouter(owner, feeRecipient, feeBps, refundWindow);
        mandate = new AgentMandate(address(router));
        if (bindNow) router.setMandate(address(mandate));
    }
}
