// SPDX-License-Identifier: UNLICENSED
pragma solidity 0.8.30;

import {Math} from "@openzeppelin/contracts/utils/math/Math.sol";

library LiqMath {
    uint256 internal constant BPS = 10_000;
    uint256 internal constant RAY = 1e27;

    /*//////////////////////////////////////////////////////////////
                         VALUE CALCULATIONS
    //////////////////////////////////////////////////////////////*/

    /// @notice Calculate the USD value of collateral.
    /// @dev Rounds down to avoid overstating collateral value.
    function collateralValue(uint256 amount, uint256 price, uint256 tokenUnit) internal pure returns (uint256) {
        return Math.mulDiv(amount, price, tokenUnit);
    }

    /// @notice Calculate the USD value of debt.
    /// @dev Rounds up to avoid understating debt.
    function debtValue(uint256 amount, uint256 price, uint256 tokenUnit) internal pure returns (uint256) {
        return Math.mulDiv(amount, price, tokenUnit, Math.Rounding.Ceil);
    }

    /*//////////////////////////////////////////////////////////////
                         BORROWING CAPACITY
    //////////////////////////////////////////////////////////////*/

    /// @notice Calculate maximum borrowable value.
    /// @param colValue Collateral value in common price units.
    /// @param ltv Loan-to-value ratio in BPS.
    function maxBorrowValue(uint256 colValue, uint256 ltv) internal pure returns (uint256) {
        return Math.mulDiv(colValue, ltv, BPS);
    }

    /// @notice Check whether a proposed debt is within borrowing capacity.
    function isBorrowAllowed(uint256 colValue, uint256 dValue, uint256 ltv) internal pure returns (bool) {
        return dValue <= maxBorrowValue(colValue, ltv);
    }

    /*//////////////////////////////////////////////////////////////
                         HEALTH FACTOR
    //////////////////////////////////////////////////////////////*/

    /// @notice Calculate health factor using RAY precision.
    /// @dev Returns type(uint256).max when debt is zero.
    function healthFactor(uint256 colValue, uint256 dValue, uint256 liquidationThreshold)
        internal
        pure
        returns (uint256)
    {
        if (dValue == 0) return type(uint256).max;

        uint256 adjustedCollateral = Math.mulDiv(colValue, liquidationThreshold, BPS);

        return Math.mulDiv(adjustedCollateral, RAY, dValue);
    }

    /// @notice Determine whether an account is liquidatable.
    /// @dev Liquidatable once debt reaches or exceeds the liquidation limit (health factor <= 1 RAY).
    function isLiquidatable(uint256 colValue, uint256 dValue, uint256 liquidationThreshold)
        internal
        pure
        returns (bool)
    {
        if (dValue == 0) return false;

        uint256 liquidationLimit = Math.mulDiv(colValue, liquidationThreshold, BPS);

        return dValue >= liquidationLimit;
    }

    /*//////////////////////////////////////////////////////////////
                         LIQUIDATION AMOUNTS
    //////////////////////////////////////////////////////////////*/

    /// @notice Calculate collateral value received by a liquidator.
    /// @param debtToCoverValue USD value of debt being repaid.
    /// @param liquidationBonus Liquidation bonus in BPS.
    /// @dev Rounds up to avoid underpaying the liquidator.
    function collateralToSeizeValue(uint256 debtToCoverValue, uint256 liquidationBonus)
        internal
        pure
        returns (uint256)
    {
        return Math.mulDiv(debtToCoverValue, BPS + liquidationBonus, BPS, Math.Rounding.Ceil);
    }

    /// @notice Convert collateral value into raw collateral token units.
    /// @dev Rounds up to ensure the liquidator receives the intended value.
    function collateralToSeizeAmount(uint256 colValue, uint256 colPrice, uint256 colUnit)
        internal
        pure
        returns (uint256)
    {
        return Math.mulDiv(colValue, colUnit, colPrice, Math.Rounding.Ceil);
    }
}
