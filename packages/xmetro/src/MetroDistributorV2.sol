// SPDX-License-Identifier: MIT
pragma solidity 0.8.38;

import {MetroDistributorBase} from "./MetroDistributorBase.sol";

contract MetroDistributorV2 is MetroDistributorBase {
    error InvalidBucketBps();
    error ZeroBurnAddress();

    uint16 public treasuryBps = 2_500;
    uint16 public buybackBps = 2_000;
    address public burnAddress;

    event BucketBpsUpdated(uint16 stakersBps, uint16 treasuryBps, uint16 buybackBps);
    event BurnAddressUpdated(address indexed oldBurnAddress, address indexed newBurnAddress);

    constructor(address xMetro_, address treasury_, address owner_) MetroDistributorBase(xMetro_, treasury_, owner_) {
        _setBurnAddress(0x000000000000000000000000000000000000dEaD);
        emit BucketBpsUpdated(stakersBps(), treasuryBps, buybackBps);
    }

    function setBucketBps(uint16 stakers, uint16 treasury_, uint16 buyback_) external onlyOwner {
        require(uint256(stakers) + treasury_ + buyback_ == BPS_DENOMINATOR, InvalidBucketBps());
        treasuryBps = treasury_;
        buybackBps = buyback_;
        emit BucketBpsUpdated(stakers, treasury_, buyback_);
    }

    function setBurnAddress(address newBurnAddress) external onlyOwner {
        _setBurnAddress(newBurnAddress);
    }

    function stakersBps() public view returns (uint16) {
        return uint16(BPS_DENOMINATOR - treasuryBps - buybackBps);
    }

    function _bucketBps() internal view override returns (uint256, uint256) {
        return (treasuryBps, buybackBps);
    }

    function _allocateMarketSupport(uint256 amount, uint256) internal pure override returns (uint256) {
        return amount;
    }

    function _buybackRecipient() internal view override returns (address) {
        return burnAddress;
    }

    function _setBurnAddress(address newBurnAddress) private {
        require(newBurnAddress != address(0), ZeroBurnAddress());
        emit BurnAddressUpdated(burnAddress, newBurnAddress);
        burnAddress = newBurnAddress;
    }
}
