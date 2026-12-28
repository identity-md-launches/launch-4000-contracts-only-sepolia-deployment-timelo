// SPDX-License-Identifier: MIT
pragma solidity ^0.8.24;

import {Test} from "forge-std/Test.sol";
import {TimeLockMerkleDropH10} from "../src/TimeLockMerkleDropH10.sol";
import {DropHandler} from "./utils/DropHandler.sol";

/// @notice What must hold after any sequence of claims, deposits, sweeps and waiting.
contract TimeLockMerkleDropH10InvariantTest is Test {
    DropHandler private handler;
    TimeLockMerkleDropH10 private drop;

    function setUp() public {
        handler = new DropHandler();
        drop = handler.drop();
        bytes4[] memory actions = new bytes4[](9);
        actions[0] = handler.wait_.selector;
        actions[1] = handler.waitForEdge.selector;
        actions[2] = handler.claimWithValidPath.selector;
        actions[3] = handler.claimWithWrongPath.selector;
        actions[4] = handler.claimWithRootAndNoPath.selector;
        actions[5] = handler.deposit.selector;
        actions[6] = handler.forceEth.selector;
        actions[7] = handler.sweepAsOwner.selector;
        actions[8] = handler.sweepAsStranger.selector;
        targetSelector(FuzzSelector({addr: address(handler), selectors: actions}));
        targetContract(address(handler));
    }

    /// @notice Every call succeeded or failed as the brief says, for the reason it says.
    /// forge-config: default.invariant.runs = 64
    function invariant_everyCallEndsAsSpecified() public view {
        assertEq(handler.surprise(), "");
    }

    /// @notice An index is claimed once, inside the window, and its record never changes afterwards.
    /// Every other index stays blank.
    /// forge-config: default.invariant.runs = 64
    function invariant_recordsAreWrittenOnceAndOnlyInTheWindow() public view {
        uint256[] memory indices = handler.indices();
        uint256 claimed;
        for (uint256 i; i < indices.length; ++i) {
            DropHandler.Expected memory expected = handler.expected(indices[i]);
            (address claimant, bytes32 leaf, uint64 claimedAt) = drop.claimRecord(indices[i]);
            assertEq(claimant, expected.claimant);
            assertEq(leaf, expected.leaf);
            assertEq(claimedAt, expected.claimedAt);
            assertEq(drop.isClaimed(indices[i]), claimedAt != 0, "bitmap and record disagree");
            if (claimedAt != 0) {
                ++claimed;
                assertGe(claimedAt, handler.OPEN());
                assertLt(claimedAt, handler.CLOSE());
            }
        }
        assertEq(claimed, handler.claims());
    }

    /// @notice The vault holds exactly what came in less what the owner took out, nothing leaves
    /// before expiry, and what left arrived at a recipient the owner named.
    /// forge-config: default.invariant.runs = 64
    function invariant_ethIsConserved() public view {
        assertEq(address(drop).balance, handler.received() - handler.swept());
        assertEq(handler.paidOut(), handler.swept());
        if (handler.time() < handler.CLOSE()) assertEq(handler.paidOut(), 0);
    }

    /// @notice The window follows the clock alone, a closed drop never reopens and there is never a token.
    /// forge-config: default.invariant.runs = 64
    function invariant_windowAndConstantsNeverMove() public {
        uint256 time = handler.time();
        vm.warp(time);
        assertEq(drop.isWindowOpen(), time >= 1_798_686_000 && time < 1_798_772_400);
        assertEq(drop.UNLOCK_AT(), 1_798_686_000);
        assertEq(drop.EXPIRES_AT(), 1_798_772_400);
        assertEq(drop.DROP_HOUR(), 10);
        assertEq(drop.owner(), handler.OWNER());
        assertEq(drop.totalSupply(), 0);
    }

    /// @notice The handler reaches every outcome the invariants are about, so they are not vacuous.
    function testHandlerReachesEveryOutcome() public {
        handler.deposit(0, 1 ether);
        handler.claimWithValidPath(0, 0, 0);
        handler.sweepAsOwner(0);
        handler.waitForEdge(0); // one second before opening
        assertEq(handler.time(), handler.OPEN() - 1);
        handler.claimWithValidPath(0, 0, 0);
        assertEq(handler.earlyRejections(), 2);
        assertEq(handler.claims(), 0);

        handler.waitForEdge(0); // opening
        handler.claimWithWrongPath(0, 0, 0, 0);
        handler.claimWithRootAndNoPath(2, 0);
        handler.claimWithValidPath(0, 0, 0);
        handler.claimWithValidPath(1, 0, 1);
        handler.waitForEdge(0); // last second
        handler.claimWithValidPath(1, 10, 1);
        handler.sweepAsOwner(0);
        assertEq(handler.proofRejections(), 2);
        assertEq(handler.duplicateRejections(), 1);
        assertEq(handler.claims(), 2);
        assertEq(handler.earlySweepRejections(), 2);

        handler.waitForEdge(0); // expiry
        assertEq(handler.time(), handler.CLOSE());
        handler.claimWithValidPath(1, 1, 1);
        assertEq(handler.lateRejections(), 1);
        handler.forceEth(2 ether);
        handler.sweepAsStranger(2, 0);
        handler.sweepAsOwner(2);
        assertEq(handler.failedPayments(), 1);
        assertEq(handler.strangerRejections(), 1);
        assertEq(handler.swept(), 0);
        handler.sweepAsOwner(3);
        handler.sweepAsOwner(4);
        handler.sweepAsOwner(0);
        assertEq(handler.swept(), 3 ether);

        invariant_everyCallEndsAsSpecified();
        invariant_recordsAreWrittenOnceAndOnlyInTheWindow();
        invariant_ethIsConserved();
        invariant_windowAndConstantsNeverMove();
    }
}
