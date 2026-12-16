// SPDX-License-Identifier: MIT
pragma solidity ^0.8.26;

/// @notice The subset of ERC-20 the checkout contracts rely on. Transfers are not called through
/// this interface: some widely used tokens return nothing, so `SafeTransfer` uses raw calls.
interface IERC20 {
    function balanceOf(address account) external view returns (uint256);
    function allowance(address owner, address spender) external view returns (uint256);
    function approve(address spender, uint256 amount) external returns (bool);
    function transfer(address to, uint256 amount) external returns (bool);
    function transferFrom(address from, address to, uint256 amount) external returns (bool);
}
