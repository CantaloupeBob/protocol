// SPDX-License-Identifier: UNLICENSED
pragma solidity ^0.8.13;

import {Test} from "forge-std/Test.sol";
import {InterestMath} from "../src/libraries/InterestMath.sol";

contract InterestMathTest is Test {
    uint256 internal constant RAY = 1e27;

    function testRayMulAndRayMulUp() public pure {
        uint256 twoRay = 2 * RAY;
        uint256 threeRay = 3 * RAY;
        uint256 sixRay = 6 * RAY;
        uint256 one = 1;
        uint256 expectedZero = 0;
        uint256 expectedOne = 1;

        uint256 product = InterestMath.rayMul(twoRay, threeRay);
        uint256 smallProduct = InterestMath.rayMul(one, one);
        uint256 roundedSmallProduct = InterestMath.rayMulUp(one, one);
        uint256 roundedProduct = InterestMath.rayMulUp(twoRay, threeRay);

        assertEq(product, sixRay);
        assertEq(smallProduct, expectedZero);
        assertEq(roundedSmallProduct, expectedOne);
        assertEq(roundedProduct, sixRay);
    }

    function testRayDivAndRayDivUp() public pure {
        uint256 twoRay = 2 * RAY;
        uint256 fourRay = 4 * RAY;
        uint256 halfRay = RAY / 2;
        uint256 one = 1;
        uint256 three = 3;
        uint256 expectedThirdRay = RAY / three;
        uint256 expectedRoundedThirdRay = expectedThirdRay + 1;

        uint256 division = InterestMath.rayDiv(twoRay, fourRay);
        uint256 smallDivision = InterestMath.rayDiv(one, three);
        uint256 roundedSmallDivision = InterestMath.rayDivUp(one, three);
        uint256 roundedDivision = InterestMath.rayDivUp(twoRay, fourRay);

        assertEq(division, halfRay);
        assertEq(smallDivision, expectedThirdRay);
        assertEq(roundedSmallDivision, expectedRoundedThirdRay);
        assertEq(roundedDivision, halfRay);
    }

    function testCompoundedInterestHandlesZeroRateOrElapsedTime() public pure {
        uint256 annualRate = RAY;
        uint256 zeroRate = 0;
        uint256 zeroElapsed = 0;
        uint256 elapsed = 100;
        uint256 expectedFactor = RAY;

        uint256 factorAtZeroElapsed = InterestMath.compoundedInterest(annualRate, zeroElapsed);
        uint256 factorAtZeroRate = InterestMath.compoundedInterest(zeroRate, elapsed);

        assertEq(factorAtZeroElapsed, expectedFactor);
        assertEq(factorAtZeroRate, expectedFactor);
    }

    function testCompoundedInterestFirstOrderTerm() public pure {
        uint256 annualRate = RAY;
        uint256 elapsed = 1;
        uint256 expectedFactor = 1_000_000_031_709_791_983_764_586_504;
        uint256 factor = InterestMath.compoundedInterest(annualRate, elapsed);

        assertEq(factor, expectedFactor);
    }

    function testCompoundedInterestSecondOrderTerm() public pure {
        uint256 annualRate = RAY;
        uint256 elapsed = 2;
        uint256 expectedFactor = 1_000_000_063_419_584_973_040_080_661;
        uint256 factor = InterestMath.compoundedInterest(annualRate, elapsed);

        assertEq(factor, expectedFactor);
    }

    function testCompoundedInterestThirdOrderTerm() public pure {
        uint256 annualRate = RAY;
        uint256 elapsed = 3;
        uint256 expectedFactor = 1_000_000_095_129_378_967_826_514_355;
        uint256 factor = InterestMath.compoundedInterest(annualRate, elapsed);

        assertEq(factor, expectedFactor);
    }

    function testNormalizedBorrowIndexAppliesInterestFactor() public pure {
        uint256 storedIndex = RAY;
        uint256 annualRate = RAY;
        uint256 elapsed = 3;
        uint256 expectedIndex = 1_000_000_095_129_378_967_826_514_355;
        uint256 currentIndex = InterestMath.normalizedBorrowIndex(storedIndex, annualRate, elapsed);

        uint256 higherStoredIndex = 2 * RAY;
        uint256 zeroElapsed = 0;
        uint256 expectedUnchangedIndex = 2 * RAY;
        uint256 unchangedIndex = InterestMath.normalizedBorrowIndex(higherStoredIndex, annualRate, zeroElapsed);

        assertEq(currentIndex, expectedIndex);
        assertEq(unchangedIndex, expectedUnchangedIndex);
    }

    function testToScaledDebtRoundsUpSoBorrowerIsFullyAccountedFor() public pure {
        uint256 fractionalAmount = 3;
        uint256 doubledIndex = 2 * RAY;
        uint256 expectedRoundedScaledDebt = 2;
        uint256 actualRoundedScaledDebt = InterestMath.toScaledDebt(fractionalAmount, doubledIndex);

        uint256 amount = 3 * RAY;
        uint256 expectedScaledDebt = 3 * RAY / 2;
        uint256 actualScaledDebt = InterestMath.toScaledDebt(amount, doubledIndex);

        assertEq(actualRoundedScaledDebt, expectedRoundedScaledDebt);
        assertEq(actualScaledDebt, expectedScaledDebt);
    }

    function testToActualDebtRoundsUp() public pure {
        uint256 scaledAmount = 3;
        uint256 index = 15 * RAY / 10;
        uint256 expectedRoundedDebt = 5;
        uint256 actualRoundedDebt = InterestMath.toActualDebt(scaledAmount, index);

        uint256 wholeScaledAmount = 2 * RAY;
        uint256 expectedDebt = 3 * RAY;
        uint256 actualDebt = InterestMath.toActualDebt(wholeScaledAmount, index);

        assertEq(actualRoundedDebt, expectedRoundedDebt);
        assertEq(actualDebt, expectedDebt);
    }

    function testAccruedInterestIsDifferenceBetweenRoundedDebts() public pure {
        uint256 scaledAmount = 3;
        uint256 previousIndex = 15 * RAY / 10;
        uint256 currentIndex = 2 * RAY;
        uint256 expectedRoundedAccruedInterest = 1;
        uint256 roundedAccruedInterest = InterestMath.accruedInterest(scaledAmount, previousIndex, currentIndex);

        uint256 wholeScaledAmount = 2 * RAY;
        uint256 rayIndex = RAY;
        uint256 higherIndex = 12 * RAY / 10;
        uint256 expectedAccruedInterest = 4 * RAY / 10;
        uint256 accruedInterest = InterestMath.accruedInterest(wholeScaledAmount, rayIndex, higherIndex);

        assertEq(roundedAccruedInterest, expectedRoundedAccruedInterest);
        assertEq(accruedInterest, expectedAccruedInterest);
    }

    function testScaledDebtReductionRoundsDown() public pure {
        uint256 fractionalRepayment = 3;
        uint256 index = 2 * RAY;
        uint256 expectedRoundedReduction = 1;
        uint256 roundedReduction = InterestMath.scaledDebtReduction(fractionalRepayment, index);

        uint256 exactRepayment = 4;
        uint256 expectedReduction = 2;
        uint256 exactReduction = InterestMath.scaledDebtReduction(exactRepayment, index);

        assertEq(roundedReduction, expectedRoundedReduction);
        assertEq(exactReduction, expectedReduction);
    }
}
