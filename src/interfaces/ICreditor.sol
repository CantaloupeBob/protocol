// SPDX-License-Identifier: UNLICENSED
pragma solidity 0.8.30;

interface ICreditor {
    function asset() external view returns (address);
    function currentDebt(address borrower) external view returns (uint256);

    function borrow(address colAsset, uint256 borrowAmount) external;
    function repay(uint256 assets) external;
    function validateWithdrawal(address colAsset, uint256 remainingColAmount, uint256 debtAmount) external view;
}
