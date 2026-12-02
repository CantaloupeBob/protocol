// SPDX-License-Identifier: UNLICENSED
pragma solidity 0.8.30;

import {ERC20} from "@openzeppelin/contracts/token/ERC20/ERC20.sol";

/// @notice Testnet-only BTC stand-in (8 decimals) with an open faucet. It is never bridged to HyperCore.
contract MockBTC is ERC20 {
    constructor() ERC20("Mock BTC", "mBTC") {}

    function decimals() public pure override returns (uint8) {
        return 8;
    }

    function mint(address to, uint256 amount) external {
        _mint(to, amount);
    }
}
