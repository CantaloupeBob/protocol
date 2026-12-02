// SPDX-License-Identifier: UNLICENSED
pragma solidity 0.8.30;

interface IAccount {
    function initialize(address owner) external;
    function loan() external view returns (address creditor, address colAsset, uint256 colAmount);
    function getHlCoreBalances() external view returns (uint256 spotUsdc, int256 perpEquityUsdc);
    function seizeCol(address to, uint256 amount) external;
    function bridgeUsdcToEvm(uint256 amount) external;
    function freePerp() external view returns (uint64);
    function sweepPerpToSpot() external returns (uint64 swept);
    function sendUsdc(address to, uint256 amount) external;
    function depositCol(address creditor, address colAsset, uint256 amount) external;
    function withdrawCol(address creditor, address colAsset, uint256 amount) external;
    function borrow(address creditor, address debtAsset, uint256 borrowAmount, uint256 marginAmount) external;
    function repay(address debtAsset, uint256 repayAmount) external;
    function depositBorrow(
        address colAsset,
        address debtAsset,
        uint256 colAmount,
        uint256 borrowAmount,
        uint256 marginAmount
    ) external;
    function repayWithdraw(
        address colAsset,
        address debtAsset,
        uint256 colAmount,
        uint256 repayAmount,
        uint256 marginAmount
    ) external;
}
