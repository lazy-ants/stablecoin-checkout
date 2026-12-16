// SPDX-License-Identifier: MIT
pragma solidity ^0.8.26;

import {Test} from "forge-std/Test.sol";
import {Deploy} from "../script/Deploy.s.sol";
import {CheckoutRouter} from "../src/CheckoutRouter.sol";
import {AgentMandate} from "../src/AgentMandate.sol";

contract DeployHarness is Deploy {
    function deployFor(address owner, address feeRecipient, uint16 feeBps, uint64 window, bool bind)
        external
        returns (CheckoutRouter, AgentMandate)
    {
        return _deploy(owner, feeRecipient, feeBps, window, bind);
    }
}

contract DeployTest is Test {
    DeployHarness internal deployer;
    address internal treasury = address(0x7EA5);

    function setUp() public {
        deployer = new DeployHarness();
    }

    function test_deploy_wiresTheContractsTogetherWhenTheDeployerOwns() public {
        (CheckoutRouter router, AgentMandate mandate) =
            deployer.deployFor(address(deployer), treasury, 150, 2 days, true);
        assertEq(router.owner(), address(deployer));
        assertEq(router.feeRecipient(), treasury);
        assertEq(router.feeBps(), 150);
        assertEq(router.refundWindow(), 2 days);
        assertEq(mandate.router(), address(router));
        assertEq(address(router.mandate()), address(mandate));
    }

    function test_deploy_leavesBindingToTheOwnerOtherwise() public {
        address owner = address(0xA0);
        (CheckoutRouter router, AgentMandate mandate) =
            deployer.deployFor(owner, treasury, 100, 1 days, false);
        assertEq(address(router.mandate()), address(0));

        vm.prank(owner);
        router.setMandate(address(mandate));
        assertEq(address(router.mandate()), address(mandate));
    }

    function test_deploy_rejectsAnInvalidConfiguration() public {
        vm.expectRevert(CheckoutRouter.InvalidFee.selector);
        deployer.deployFor(address(0xA0), treasury, 501, 1 days, false);
    }

    function test_run_readsTheEnvironmentAndDeploys() public {
        vm.setEnv("OWNER", vm.toString(address(0xA0)));
        vm.setEnv("FEE_RECIPIENT", vm.toString(treasury));
        vm.setEnv("FEE_BPS", "75");
        vm.setEnv("REFUND_WINDOW", "3600");
        (CheckoutRouter router, AgentMandate mandate) = new Deploy().run();
        assertEq(router.owner(), address(0xA0));
        assertEq(router.feeBps(), 75);
        assertEq(router.refundWindow(), 3600);
        assertEq(mandate.router(), address(router));
    }
}
