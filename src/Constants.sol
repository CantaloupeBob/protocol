// SPDX-License-Identifier: UNLICENSED
pragma solidity 0.8.30;

// Chainlink Price Feeds - HyperEVM mainnet
address constant USDC_PRICE_FEED = 0xA0Adc43ce7AfE3EE7d7eac3C994E178D0620223B;
address constant ETH_PRICE_FEED = 0x017151e74fB3a393673B5B5149F53578c0Fa55B0;
address constant HYPE_PRICE_FEED = 0xa5a72eF19F82A579431186402425593a559ed352;

// Tokens - HyperEVM mainnet
address constant WETH = 0xA3D68b74bF0528fdD07263c60d6488749044914b;
address constant WHYPE = 0x5555555555555555555555555555555555555555;

uint32 constant TESTNET_BTC_PERP_INDEX = 3;

uint256 constant HYPEREVM_TESTNET_CHAIN_ID = 998;

function isHyperEvmTestnet() view returns (bool) {
    return block.chainid == HYPEREVM_TESTNET_CHAIN_ID;
}
