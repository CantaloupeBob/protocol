// SPDX-License-Identifier: UNLICENSED
pragma solidity 0.8.30;

interface IAddressRegistry {
    function accountFactory() external view returns (address);
    function oracle() external view returns (address);
    function resolveCreditor(address token) external view returns (address);
}
