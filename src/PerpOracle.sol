// SPDX-License-Identifier: UNLICENSED
pragma solidity 0.8.30;

import {Ownable} from "@openzeppelin/contracts/access/Ownable.sol";
import {IERC20Metadata} from "@openzeppelin/contracts/token/ERC20/extensions/IERC20Metadata.sol";
import {PrecompileLib} from "@hyper-evm-lib/src/PrecompileLib.sol";
import {IOracle} from "src/interfaces/IOracle.sol";

/// @notice Testnet oracle for chains without Chainlink feeds. Prices a token from the HyperCore oracle price
/// of its configured perp market, or at a fixed $1 for pegged assets (e.g. USDC).
contract PerpOracle is IOracle, Ownable {
    error PerpOracle__InvalidLength();
    error PerpOracle__NotConfigured();
    error PerpOracle__InvalidPrice();

    /// @dev Marks a token as a $1 stable instead of a perp-priced asset.
    uint32 public constant PEGGED = type(uint32).max;
    /// @dev HyperCore perp oracle prices have 6 decimals after normalization.
    uint256 private constant PERP_PX_SCALE = 1e12;

    struct Market {
        uint32 perpIndex;
        bool set;
    }

    mapping(address token => Market) public tokenToMarket;

    constructor(address owner, address[] memory tokens, uint32[] memory perpIndexes) Ownable(owner) {
        require(tokens.length == perpIndexes.length, PerpOracle__InvalidLength());
        for (uint256 i = 0; i < tokens.length; i++) {
            tokenToMarket[tokens[i]] = Market({perpIndex: perpIndexes[i], set: true});
        }
    }

    function getPrice(address token) public view returns (uint256 price) {
        Market memory market = tokenToMarket[token];
        require(market.set, PerpOracle__NotConfigured());

        if (market.perpIndex == PEGGED) return 1e18;

        price = PrecompileLib.normalizedOraclePx(market.perpIndex) * PERP_PX_SCALE;
        require(price > 0, PerpOracle__InvalidPrice());
    }

    function getPriceAndUnit(address token) external view returns (uint256, uint256) {
        return (getPrice(token), 10 ** uint256(IERC20Metadata(token).decimals()));
    }

    /// @notice Sets the perp market for `token`; pass `PEGGED` for a $1 asset.
    function setMarket(address token, uint32 perpIndex) external onlyOwner {
        tokenToMarket[token] = Market({perpIndex: perpIndex, set: true});
    }
}
