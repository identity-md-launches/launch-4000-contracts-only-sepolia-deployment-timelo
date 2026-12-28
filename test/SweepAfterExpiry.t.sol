// SPDX-License-Identifier: MIT
pragma solidity ^0.8.24;

import {Test} from "forge-std/Test.sol";
import {ReentrancyGuard} from "@openzeppelin/contracts/utils/ReentrancyGuard.sol";
import {TimeLockMerkleDropH10} from "../src/TimeLockMerkleDropH10.sol";

/// @dev Runs at the owner's address in one test so authorization cannot mask a missing guard.
contract ReenteringOwner {
    bytes4 public nestedError;

    receive() external payable {
        try TimeLockMerkleDropH10(payable(msg.sender)).sweepAfterExpiry(payable(address(this))) {
            revert("nested sweep succeeded");
        } catch (bytes memory reason) {
            nestedError = bytes4(reason);
        }
    }
}

contract SweepAfterExpiryTest is Test {
    address private constant OWNER = 0x293a101C65A367263141E0F354f1c6fCD190CEf3;
    uint64 private constant CLOSE = 1_798_772_400;
    TimeLockMerkleDropH10 private drop;
    address payable private recipient;

    function setUp() public {
        drop = new TimeLockMerkleDropH10();
        recipient = payable(makeAddr("recipient"));
        _deposit(1 ether);
    }

    function testOwnerCannotSweepBeforeOpeningOrDuringWindow() public {
        uint64 open = drop.UNLOCK_AT();
        uint64[3] memory times = [open - 1, open, CLOSE - 1];
        for (uint256 i; i < times.length; ++i) {
            vm.warp(times[i]);
            vm.prank(OWNER);
            vm.expectRevert(TimeLockMerkleDropH10.NotExpired.selector);
            drop.sweepAfterExpiry(recipient);
        }
        assertEq(address(drop).balance, 1 ether);
        assertEq(recipient.balance, 0);
    }

    function testOnlyOwnerCanSweepExactlyAtExpiry() public {
        vm.warp(CLOSE);
        // Even the contract that deployed the vault has no privileges.
        vm.expectRevert(TimeLockMerkleDropH10.NotOwner.selector);
        drop.sweepAfterExpiry(recipient);
        assertEq(address(drop).balance, 1 ether);

        vm.expectEmit(true, false, false, true, address(drop));
        emit TimeLockMerkleDropH10.Swept(recipient, 1 ether);
        vm.prank(OWNER);
        drop.sweepAfterExpiry(recipient);
        assertEq(address(drop).balance, 0);
        assertEq(recipient.balance, 1 ether);
    }

    function testRejectsZeroAndSelfRecipients() public {
        vm.warp(CLOSE);
        vm.startPrank(OWNER);
        vm.expectRevert(TimeLockMerkleDropH10.InvalidRecipient.selector);
        drop.sweepAfterExpiry(payable(address(0)));
        vm.expectRevert(TimeLockMerkleDropH10.InvalidRecipient.selector);
        drop.sweepAfterExpiry(payable(address(drop)));
        vm.stopPrank();
        assertEq(address(drop).balance, 1 ether);
    }

    function testRejectedPaymentRollsBackAndAllowsRetry() public {
        vm.warp(CLOSE + 1);
        vm.startPrank(OWNER);
        // This test contract has no payable receiver.
        vm.expectRevert(TimeLockMerkleDropH10.SweepFailed.selector);
        drop.sweepAfterExpiry(payable(address(this)));
        assertEq(address(drop).balance, 1 ether);
        drop.sweepAfterExpiry(recipient);
        assertEq(address(drop).balance, 0);
        assertEq(recipient.balance, 1 ether);
        // No callback on an empty balance, even to a rejecting recipient.
        drop.sweepAfterExpiry(payable(address(this)));
        vm.stopPrank();
    }

    function testGuardBlocksOwnerReentryDuringPayment() public {
        vm.warp(CLOSE);
        vm.etch(OWNER, type(ReenteringOwner).runtimeCode);
        vm.prank(OWNER);
        drop.sweepAfterExpiry(payable(OWNER));
        assertEq(ReenteringOwner(payable(OWNER)).nestedError(), ReentrancyGuard.ReentrancyGuardReentrantCall.selector);
        assertEq(OWNER.balance, 1 ether);
        assertEq(address(drop).balance, 0);
    }

    function testFuzzOnlyOwnerCanRecoverLaterDeposits(address caller, uint96 amount, uint32 delay) public {
        vm.assume(caller != OWNER);
        vm.warp(CLOSE);
        vm.prank(OWNER);
        drop.sweepAfterExpiry(recipient);

        vm.warp(CLOSE + 1 + delay);
        _deposit(amount);
        vm.prank(caller);
        vm.expectRevert(TimeLockMerkleDropH10.NotOwner.selector);
        drop.sweepAfterExpiry(recipient);
        assertEq(address(drop).balance, amount);

        vm.prank(OWNER);
        drop.sweepAfterExpiry(recipient);
        assertEq(address(drop).balance, 0);
        assertEq(recipient.balance, 1 ether + uint256(amount));
    }

    function _deposit(uint256 amount) private {
        vm.deal(address(this), amount);
        (bool success,) = address(drop).call{value: amount}("");
        assertTrue(success);
    }
}
