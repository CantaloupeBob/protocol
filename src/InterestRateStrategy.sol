// SPDX-License-Identifier: UNLICENSED
pragma solidity 0.8.30;

import {Ownable} from "@openzeppelin/contracts/access/Ownable.sol";
import {IInterestRateStrategy} from "src/interfaces/IInterestRateStrategy.sol";

contract DefaultInterestRateStrategy is IInterestRateStrategy, Ownable {
    uint256 internal constant RAY = 1e27;

    uint256 public baseRate;
    uint256 public rateSlope1;
    uint256 public rateSlope2;
    uint256 public optimalUsageRatio;

    constructor(address owner, uint256 baseBorrowRate, uint256 slope1, uint256 slope2, uint256 optimalUsage)
        Ownable(owner)
    {
        baseBorrowRate = baseRate;
        rateSlope1 = slope1;
        rateSlope2 = slope2;
        optimalUsageRatio = optimalUsage;
    }

    function calculateBorrowRate(uint256 utilization) external view returns (uint256) {
        if (utilization <= optimalUsageRatio) {
            return baseRate + (utilization * rateSlope1) / optimalUsageRatio;
        }
        uint256 excessUtilization = utilization - optimalUsageRatio;
        uint256 excessRatio = excessUtilization * RAY / (RAY - optimalUsageRatio);
        return baseRate + rateSlope1 + (excessRatio * rateSlope2) / RAY;
    }

    function setBaseRate(uint256 newBaseRate) external onlyOwner {
        baseRate = newBaseRate;
    }

    function setSlope1(uint256 newSlope1) external onlyOwner {
        rateSlope1 = newSlope1;
    }

    function setSlope2(uint256 newSlope2) external onlyOwner {
        rateSlope2 = newSlope2;
    }

    function setOptimalUsageRatio(uint256 newOptimalUsageRatio) external onlyOwner {
        optimalUsageRatio = newOptimalUsageRatio;
    }
}
