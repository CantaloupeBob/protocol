// SPDX-License-Identifier: UNLICENSED
pragma solidity 0.8.30;

interface ICreditor {
    function asset() external view returns (address);
    function currentDebt(address borrower) external view returns (uint256);

    function borrow(uint256 borrowAmount) external;
    function repay(uint256 assets) external;
    function validateWithdrawal(uint256 remainingColAmount, uint256 debtAmount) external view;
    /// @notice Reverts unless the loan stays within LTV after `coreUsdcOut` of Core USDC leaves the account.
    function validateCoreWithdrawal(uint256 coreUsdcOut, uint256 debtAmount) external view;
    function isInLiquidation(address borrower) external view returns (bool);
}
