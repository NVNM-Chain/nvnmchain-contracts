// SPDX-License-Identifier: LGPL-3.0-only
pragma solidity ^0.8.28;

/// @title IAnchoring
/// @notice The x/anchoring precompile's interface, copied from `HumanABI` in the chain's
///         `x/anchoring/precompile/anchoring.go`. Any change to a type or its order moves a
///         selector; `test/Selectors.t.sol` pins them.
/// @dev Anyone may create a registry under any name and anchor any checksum in it, so a match
///      by name or checksum vouches for nothing: filter by the registries you trust.
interface IAnchoring {
    /// @dev `addRecord` ignores `timestamp`, `recordId`, `index` and `isLatest`: the chain sets the
    ///      first three, and a reader works out the last.
    struct Record {
        string uri;
        string checksum;
        string checksumAlgo;
        string metadata;
        string timestamp;
        string status;
        uint64 recordId;
        uint64 index;
        bool isLatest;
        uint64 registryId;
    }

    /// @param creator The creator's bech32 address.
    /// @param createdAt The block time, formatted like `Record.timestamp`.
    struct Registry {
        uint64 id;
        string name;
        string description;
        string creator;
        string createdAt;
        string metadata;
    }

    /// The Cosmos paging pair, for `registries`: `nextKey` is a cursor to send back as `key`. Pin
    /// every call of a walk to one block to read one snapshot. `countTotal` is ignored.
    struct PageRequest {
        bytes key;
        uint64 offset;
        uint64 limit;
        bool countTotal;
        bool reverse;
    }

    struct PageResponse {
        bytes nextKey;
        uint64 total;
    }

    /// @dev Copied from `HumanABI` too: a changed signature moves topic0, and log filters
    ///      stop matching without an error.
    event AddRegistry(address indexed caller, uint64 registryId, string name);
    event AddRecord(address indexed caller, uint64 registryId, uint64 recordId, uint64 index, string checksum);
    event UpdateRecordStatus(address indexed caller, uint64 registryId, uint64 recordId, uint64 index, string status);
    /// A record's content, which the contract does not store.
    event RecordData(
        uint64 indexed registryId,
        bytes32 indexed checksumHash,
        uint64 indexed recordId,
        string checksum,
        string uri,
        string checksumAlgo,
        string metadata,
        string status
    );
    /// Follows the `UpdateRecordStatus` of a status change in the tree, with its number in the registry.
    event StatusChange(uint64 indexed registryId, uint64 change);
    event GrantRole(address indexed caller, uint64 registryId, string checksum, address account, string role);
    event RevokeRole(address indexed caller, uint64 registryId, string checksum, address account, string role);

    function addRegistry(string calldata name, string calldata description, string calldata metadata)
        external
        returns (uint64 registryId);

    /// @notice Anchors a record under its registry's next id, its content in `RecordData`. A
    ///         checksum anchored again is another record, and its highest id is the latest.
    function addRecord(Record calldata record) external returns (uint64 recordId);

    /// @notice Sets the status of any record, not only a checksum's latest. An admin or editor of the
    ///         registry can change it again at any time, so the last `UpdateRecordStatus` counts.
    ///         `index` is 1, but for the versions an earlier build kept in storage; one the record
    ///         does not have changes nothing.
    function updateRecordStatus(uint64 registryId, uint64 recordId, uint64 index, string calldata status) external;

    /// @notice The Merkle Mountain Range over every record and status change since records left
    ///         storage: its `peaks` from the highest down, and the `root` over them.
    /// @dev `MMR` has the hashing. Each `RecordData`, and each `UpdateRecordStatus` that a
    ///      `StatusChange` follows, is a leaf, in log order, so the events alone prove any of them.
    ///      A leaf commits to
    ///      `keccak256(abi.encode(bytes32("record"), registryId, recordId, caller, timestamp,
    ///      keccak256(abi.encode(checksum, uri, checksumAlgo, metadata, status))))` or
    ///      `keccak256(abi.encode(bytes32("status"), registryId, change, recordId, index, caller,
    ///      timestamp, keccak256(bytes(status))))`, `timestamp` being the block's in seconds and
    ///      `change` the registry's count of status changes, from 1. No single proof shows that a
    ///      leaf does not exist: for that a client needs every leaf of the registry, up to the
    ///      counts its word of `_recordCount` holds. Ids an earlier build stored count there too
    ///      and have no leaf: look for those in that build's slots.
    function mmrState() external view returns (uint64 leafCount, bytes32[] memory peaks, bytes32 root);

    function registries(uint64 registryId, PageRequest calldata pagination)
        external
        view
        returns (Registry[] memory registriesOut, PageResponse memory paginationOut);

    function grantRole(uint64 registryId, string calldata checksum, address account, string calldata role) external;

    function revokeRole(uint64 registryId, string calldata checksum, address account, string calldata role) external;
}
