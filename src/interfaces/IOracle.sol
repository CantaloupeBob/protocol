// SPDX-License-Identifier: UNLICENSED
pragma solidity 0.8.30;

interface IOracle {
    function getPrice(address token) external view returns (uint256);
}
