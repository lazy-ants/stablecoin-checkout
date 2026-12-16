// SPDX-License-Identifier: MIT
pragma solidity ^0.8.26;

interface IAgentMandate {
    /// @notice The router bound to this mandate registry.
    function router() external view returns (address);

    /// @notice Checks that `agent` may spend `amount` of `token` for `payer` at `merchant` and
    /// records the spend. Reverts otherwise. Only the bound router may call this.
    function consume(address payer, address agent, address merchant, address token, uint256 amount)
        external;
}
