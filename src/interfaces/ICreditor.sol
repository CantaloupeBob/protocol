// SPDX-License-Identifier: UNLICENSED
pragma solidity 0.8.30;

interface ICreditor {
    function borrow(address colAsset, uint256 colAmount, uint256 borrowAmount) external;
}
