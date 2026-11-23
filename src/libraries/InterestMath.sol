// SPDX-License-Identifier: MIT
pragma solidity ^0.8.24;

import {Math} from "@openzeppelin/contracts/utils/math/Math.sol";

library InterestMath {
    uint256 internal constant RAY = 1e27;
    uint256 internal constant SECONDS_PER_YEAR = 365 days;

    /*//////////////////////////////////////////////////////////////
                            RAY ARITHMETIC
    //////////////////////////////////////////////////////////////*/

    /// @notice Multiply two RAY-scaled values.
    function rayMul(uint256 a, uint256 b) internal pure returns (uint256) {
        return Math.mulDiv(a, b, RAY);
    }

    /// @notice Multiply two RAY-scaled values, rounding up.
    function rayMulUp(uint256 a, uint256 b) internal pure returns (uint256) {
        return Math.mulDiv(a, b, RAY, Math.Rounding.Ceil);
    }

    /// @notice Divide two RAY-scaled values.
    function rayDiv(uint256 a, uint256 b) internal pure returns (uint256) {
        return Math.mulDiv(a, RAY, b);
    }

    /// @notice Divide two RAY-scaled values, rounding up.
    function rayDivUp(uint256 a, uint256 b) internal pure returns (uint256) {
        return Math.mulDiv(a, RAY, b, Math.Rounding.Ceil);
    }

    /*//////////////////////////////////////////////////////////////
                          INTEREST FACTORS
    //////////////////////////////////////////////////////////////*/

    /// @notice Calculate simple interest factor.
    /// @param rate Annualized rate, expressed in RAY.
    /// @param elapsed Elapsed time in seconds.
    /// @return Interest multiplier, expressed in RAY.
    function linearInterest(uint256 rate, uint256 elapsed) internal pure returns (uint256) {
        uint256 interest = Math.mulDiv(rate, elapsed, SECONDS_PER_YEAR);
        return RAY + interest;
    }

    /// @notice Calculate compounded interest factor.
    /// @dev third-order binomial approximation.
    /// @param rate Annualized rate, expressed in RAY.
    /// @param elapsed Elapsed time in seconds.
    /// @return Interest multiplier, expressed in RAY.
    function compoundedInterest(uint256 rate, uint256 elapsed) internal pure returns (uint256) {
        if (elapsed == 0 || rate == 0) return RAY;

        uint256 ratePerSecond = rate / SECONDS_PER_YEAR;
        uint256 rateSquared = rayMul(ratePerSecond, ratePerSecond);
        uint256 rateCubed = rayMul(rateSquared, ratePerSecond);
        uint256 firstTerm = ratePerSecond * elapsed;
        uint256 secondTerm = Math.mulDiv(rateSquared, elapsed * (elapsed - 1), 2);
        uint256 thirdTerm = elapsed > 2 ? Math.mulDiv(rateCubed, elapsed * (elapsed - 1) * (elapsed - 2), 6) : 0;
        return RAY + firstTerm + secondTerm + thirdTerm;
    }

    /*//////////////////////////////////////////////////////////////
                          BORROW INDEX
    //////////////////////////////////////////////////////////////*/

    /// @notice Calculate the current normalized borrow index.
    function normalizedBorrowIndex(uint256 storedIndex, uint256 rate, uint256 elapsed) internal pure returns (uint256) {
        uint256 interestFactor = compoundedInterest(rate, elapsed);
        return rayMul(storedIndex, interestFactor);
    }

    /*//////////////////////////////////////////////////////////////
                          DEBT ACCOUNTING
    //////////////////////////////////////////////////////////////*/

    /// @notice Convert actual debt into scaled debt.
    function toScaledDebt(uint256 amount, uint256 index) internal pure returns (uint256) {
        return Math.mulDiv(amount, RAY, index, Math.Rounding.Ceil);
    }

    /// @notice Convert scaled debt into actual debt.
    function toActualDebt(uint256 scaledAmount, uint256 index) internal pure returns (uint256) {
        return Math.mulDiv(scaledAmount, index, RAY, Math.Rounding.Ceil);
    }

    /// @notice Calculate total outstanding debt.
    function totalDebt(uint256 totalScaledDebt, uint256 index) internal pure returns (uint256) {
        return toActualDebt(totalScaledDebt, index);
    }

    /// @notice Calculate interest accrued since a previous index.
    function accruedInterest(uint256 scaledDebt, uint256 previousIndex, uint256 currentIndex)
        internal
        pure
        returns (uint256)
    {
        uint256 previousDebt = toActualDebt(scaledDebt, previousIndex);
        uint256 currentDebt = toActualDebt(scaledDebt, currentIndex);
        return currentDebt - previousDebt;
    }

    /*//////////////////////////////////////////////////////////////
                          REPAYMENT ACCOUNTING
    //////////////////////////////////////////////////////////////*/

    /// @notice Calculate scaled debt reduction for a repayment.
    function scaledDebtReduction(uint256 repayment, uint256 index) internal pure returns (uint256) {
        return Math.mulDiv(repayment, RAY, index);
    }
}
