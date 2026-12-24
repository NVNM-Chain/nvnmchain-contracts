// SPDX-License-Identifier: LGPL-3.0-only
pragma solidity ^0.8.28;

/// The indexer's half of `MMR`, written apart from it: every node is worked out from the leaves,
/// none carried over from an append.
library Proofs {
    /// The perfect tree over leaves `from` to `from + 2^height`.
    function subtree(bytes32[] memory commitments, uint256 from, uint256 height) internal pure returns (bytes32) {
        if (height == 0) return keccak256(abi.encodePacked("leaf", commitments[from]));
        bytes32 left = subtree(commitments, from, height - 1);
        bytes32 right = subtree(commitments, from + (1 << (height - 1)), height - 1);
        return keccak256(abi.encodePacked("merge", left, right));
    }

    /// The tree a leaf is under: its peak's place from the highest, first leaf and height.
    function mountain(uint256 leafCount, uint256 leaf)
        internal
        pure
        returns (uint256 at, uint256 from, uint256 height)
    {
        height = 64;
        while (true) {
            height--;
            if ((leafCount >> height) & 1 == 0) continue;
            if (leaf < from + (1 << height)) return (at, from, height);
            from += 1 << height;
            at++;
        }
    }

    function root(bytes32[] memory commitments) internal pure returns (bytes32 out) {
        uint256 from = 0;
        while (from < commitments.length) {
            (,, uint256 height) = mountain(commitments.length, from);
            bytes32 peak = subtree(commitments, from, height);
            out = from == 0 ? peak : keccak256(abi.encodePacked("bag", out, peak));
            from += 1 << height;
        }
    }

    /// The siblings from a leaf up to its peak.
    function prove(bytes32[] memory commitments, uint256 leaf) internal pure returns (bytes32[] memory siblings) {
        (, uint256 from, uint256 height) = mountain(commitments.length, leaf);
        siblings = new bytes32[](height);
        for (uint256 level = 0; level < height; level++) {
            uint256 sibling = ((leaf - from) >> level) ^ 1;
            siblings[level] = subtree(commitments, from + (sibling << level), level);
        }
    }

    /// The client's check, against the count and peaks the chain gives.
    function verify(
        bytes32 commitment,
        uint256 leaf,
        bytes32[] memory siblings,
        uint256 leafCount,
        bytes32[] memory peaks
    ) internal pure returns (bool) {
        (uint256 at, uint256 from, uint256 height) = mountain(leafCount, leaf);
        if (siblings.length != height) return false;
        bytes32 node = keccak256(abi.encodePacked("leaf", commitment));
        for (uint256 level = 0; level < height; level++) {
            node = ((leaf - from) >> level) & 1 == 0
                ? keccak256(abi.encodePacked("merge", node, siblings[level]))
                : keccak256(abi.encodePacked("merge", siblings[level], node));
        }
        return node == peaks[at];
    }
}
