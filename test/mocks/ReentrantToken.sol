// SPDX-License-Identifier: MIT
pragma solidity ^0.8.26;

import {MockERC20} from "./MockERC20.sol";

/// @dev A token that calls back into a target in the middle of `transferFrom`, the way a token
/// with transfer hooks could. The callback outcome is recorded so tests can inspect it.
contract ReentrantToken is MockERC20 {
    address public target;
    bytes public payload;
    bool public reentered;
    bool public reentrySucceeded;
    bytes public reentryResult;

    function arm(address target_, bytes calldata payload_) external {
        target = target_;
        payload = payload_;
        reentered = false;
    }

    function transferFrom(address from, address to, uint256 amount)
        external
        override
        returns (bool)
    {
        if (target != address(0) && !reentered) {
            reentered = true;
            (reentrySucceeded, reentryResult) = target.call(payload);
        }
        _spend(from, amount);
        _move(from, to, amount);
        return true;
    }
}
