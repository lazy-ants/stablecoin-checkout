// SPDX-License-Identifier: MIT
pragma solidity ^0.8.26;

/// @dev Reports failure by returning `false` instead of reverting.
contract FalseReturnToken {
    function balanceOf(address) external pure returns (uint256) {
        return 0;
    }

    function transfer(address, uint256) external pure returns (bool) {
        return false;
    }

    function transferFrom(address, address, uint256) external pure returns (bool) {
        return false;
    }
}
