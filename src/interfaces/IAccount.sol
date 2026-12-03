// SPDX-License-Identifier: UNLICENSED
pragma solidity 0.8.30;

interface IAccount {
    /// @notice Collateral pledged to the loan's creditor.
    event CollateralDeposited(address indexed creditor, address indexed colAsset, uint256 amount);
    event CollateralWithdrawn(address indexed creditor, address indexed colAsset, uint256 amount);
    /// @notice Liquidation: collateral moved to the liquidator.
    event CollateralSeized(address indexed to, uint256 amount);
    /// @param borrowAmount Total borrowed from the creditor (the user receives `borrowAmount - marginAmount` on EVM).
    /// @param marginAmount Portion bridged to HyperCore.
    /// @param marginToPerp True if the margin went straight to perp, false if it landed in Core spot (e.g. first
    /// borrow, which activates the Core account) and still has to be moved to perp.
    event Borrowed(address indexed creditor, uint256 borrowAmount, uint256 marginAmount, bool marginToPerp);
    event Repaid(address indexed creditor, uint256 amount);
    /// @notice EVM USDC bridged into HyperCore. `toPerp` false means Core spot.
    event HlCoreMarginDeposited(uint256 amount, bool toPerp);
    /// @notice An API wallet (agent) was submitted to HyperCore for approval. It becomes active asynchronously.
    event TradingEnabled(address indexed apiWallet, string apiWalletName);
    /// @notice Core perp -> Core spot USD class transfer was submitted. `amount` has 6 decimals.
    event HlCorePerpToSpot(uint64 amount);
    /// @notice Core spot USDC -> this account's HyperEVM balance was submitted. `amount` is in EVM USDC units.
    event HlCoreBridgedToEvm(uint256 amount);
    /// @notice USDC held by the account on HyperEVM was sent to the owner.
    event UsdcWithdrawn(address indexed to, uint256 amount);

    function initialize(address owner) external;
    function loan() external view returns (address creditor, address colAsset, uint256 colAmount);
    function getHlCoreBalances() external view returns (uint256 spotUsdc, int256 perpEquityUsdc);
    function seizeCol(address to, uint256 amount) external;
    function bridgeUsdcToEvm(uint256 amount) external;
    function freePerp() external view returns (uint64);
    function sweepPerpToSpot() external returns (uint64 swept);
    function sendUsdc(address to, uint256 amount) external;
    function withdrawPerpToSpot(uint64 amount) external;
    function bridgeHlCoreToEvm(uint256 amount) external;
    function withdrawUsdc(uint256 amount) external;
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
