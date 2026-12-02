// SPDX-License-Identifier: UNLICENSED
pragma solidity 0.8.30;

import {ERC20} from "@openzeppelin/contracts/token/ERC20/ERC20.sol";
import {Ownable} from "@openzeppelin/contracts/access/Ownable.sol";

/// @notice Testnet-only BTC stand-in (8 decimals), mintable only by the owner. It is never bridged to HyperCore.
contract MockBTC is ERC20, Ownable {
    constructor(address owner) ERC20("Mock BTC", "mBTC") Ownable(owner) {}

    function decimals() public pure override returns (uint8) {
        return 8;
    }

    function mint(address to, uint256 amount) external onlyOwner {
        _mint(to, amount);
    }
}
