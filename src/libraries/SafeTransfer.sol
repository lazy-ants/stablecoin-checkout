// SPDX-License-Identifier: MIT
pragma solidity ^0.8.26;

import {IERC20} from "../interfaces/IERC20.sol";

/// @notice ERC-20 transfers that tolerate tokens returning no value and reject tokens returning
/// `false`. A call to an address without code is an error, not a silent success.
library SafeTransfer {
    error NotAContract(address token);
    error TransferFailed(address token);

    function safeTransfer(address token, address to, uint256 amount) internal {
        _call(token, abi.encodeCall(IERC20.transfer, (to, amount)));
    }

    function safeTransferFrom(address token, address from, address to, uint256 amount) internal {
        _call(token, abi.encodeCall(IERC20.transferFrom, (from, to, amount)));
    }

    function _call(address token, bytes memory data) private {
        if (token.code.length == 0) revert NotAContract(token);
        (bool ok, bytes memory ret) = token.call(data);
        if (!ok) revert TransferFailed(token);
        if (ret.length != 0) {
            if (ret.length != 32 || abi.decode(ret, (uint256)) != 1) revert TransferFailed(token);
        }
    }
}
