// SPDX-License-Identifier: LGPL-3.0-only
pragma solidity ^0.8.28;

/// @title MMR
/// @notice A Merkle Mountain Range that keeps a leaf count and the peaks, but no leaf.
/// @dev A leaf is `keccak256("leaf" ‖ commitment)`, a parent `keccak256("merge" ‖ left ‖ right)`,
///      and the root bags the peaks from the highest down, `keccak256("bag" ‖ acc ‖ peak)`.
library MMR {
    struct Tree {
        uint64 leafCount;
        /// The block of the first leaf, where an index of the tree starts.
        uint64 since;
        /// By height. The count's set bits say which are live; a merged one keeps its slot, so
        /// the next peak that high does not pay for a new one.
        bytes32[64] peaks;
    }

    /// Adds a leaf, merging peaks of equal height as a binary counter carries.
    function append(Tree storage tree, bytes32 commitment) internal {
        uint64 leafCount = tree.leafCount;
        // forge-lint: disable-next-line(unsafe-typecast)
        if (leafCount == 0) tree.since = uint64(block.number);
        bytes32 node = keccak256(abi.encodePacked("leaf", commitment));
        uint256 height = 0;
        for (; (leafCount >> height) & 1 == 1; height++) {
            node = keccak256(abi.encodePacked("merge", tree.peaks[height], node));
        }
        tree.peaks[height] = node;
        tree.leafCount = leafCount + 1;
    }

    /// The live peaks, highest first, and the root over them: zero for an empty tree.
    function state(Tree storage tree) internal view returns (uint64 leafCount, bytes32[] memory peaks, bytes32 root) {
        leafCount = tree.leafCount;
        peaks = new bytes32[](64);
        uint256 n = 0;
        for (uint256 height = 64; height > 0;) {
            height--;
            if ((leafCount >> height) & 1 == 0) continue;
            bytes32 peak = tree.peaks[height];
            root = n == 0 ? peak : keccak256(abi.encodePacked("bag", root, peak));
            peaks[n++] = peak;
        }
        assembly ("memory-safe") {
            mstore(peaks, n)
        }
    }
}
