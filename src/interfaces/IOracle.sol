// SPDX-License-Identifier: UNLICENSED
pragma solidity 0.8.30;

interface IOracle {
    function getPrice(address token) external view returns (uint256);
    /// @return price USD price (18 decimals) of one whole token.
    /// @return unit 10 ** token decimals.
    function getPriceAndUnit(address token) external view returns (uint256 price, uint256 unit);
}
