// SPDX-License-Identifier: UNLICENSED
pragma solidity 0.8.30;

import {AggregatorV3Interface} from "@chainlink/contracts/src/v0.8/shared/interfaces/AggregatorV3Interface.sol";
import {Ownable} from "@openzeppelin/contracts/access/Ownable.sol";
import {IERC20Metadata} from "@openzeppelin/contracts/token/ERC20/extensions/IERC20Metadata.sol";
import {IOracle} from "src/interfaces/IOracle.sol";
import {console} from "forge-std/console.sol";

contract Oracle is IOracle, Ownable {
    error Oracle__InvalidLength();
    error Oracle__InvalidFeed();
    error Oracle__StalePrice();
    error Oracle__InvalidPrice();
    error Oracle__InvalidTimestamp();

    struct FeedData {
        address dataFeed;
        uint256 maxPriceAge;
    }

    mapping(address token => FeedData) public tokenToFeed;

    constructor(address owner, address[] memory tokens, address[] memory dataFeeds, uint256[] memory priceAges)
        Ownable(owner)
    {
        require(tokens.length == dataFeeds.length && tokens.length == priceAges.length, Oracle__InvalidLength());

        for (uint256 i = 0; i < tokens.length; i++) {
            tokenToFeed[tokens[i]] = FeedData({dataFeed: dataFeeds[i], maxPriceAge: priceAges[i]});
        }
    }

    function getPrice(address token) public view returns (uint256) {
        FeedData memory feedData = tokenToFeed[token];
        AggregatorV3Interface feed = AggregatorV3Interface(feedData.dataFeed);

        (, int256 answer,, uint256 updatedAt,) = feed.latestRoundData();

        require(answer > 0, Oracle__InvalidPrice());
        require(updatedAt != 0, Oracle__InvalidTimestamp());
        require(block.timestamp - updatedAt <= feedData.maxPriceAge, Oracle__StalePrice());

        return uint256(answer) * 10 ** (18 - feed.decimals());
    }

    function getPriceAndUnit(address token) external view returns (uint256, uint256) {
        return (getPrice(token), 10 ** uint256(IERC20Metadata(token).decimals()));
    }

    function setDataFeed(address token, address feed) external onlyOwner {
        FeedData storage $ = tokenToFeed[token];
        $.dataFeed = feed;
    }

    function setMaxPriceStaleness(address token, uint256 priceAge) external onlyOwner {
        FeedData storage $ = tokenToFeed[token];
        $.maxPriceAge = priceAge;
    }
}
