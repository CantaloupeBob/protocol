// SPDX-License-Identifier: UNLICENSED
pragma solidity 0.8.30;

interface IInterestRateStrategy {
    function calculateBorrowRate(uint256 utilization) external view returns (uint256);
}
