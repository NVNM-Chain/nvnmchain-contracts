// SPDX-License-Identifier: LGPL-3.0-only
pragma solidity ^0.8.28;

/// @title IAnchoring
/// @notice The x/anchoring precompile's interface, copied from `HumanABI` in the chain's
///         `x/anchoring/precompile/anchoring.go`. Any change to a type or its order moves a
///         selector; `test/Selectors.t.sol` pins them.
/// @dev Anyone may create a registry under any name and anchor any checksum in it, so a match
///      by name or checksum vouches for nothing: filter by the registries you trust.
interface IAnchoring {
    /// @param timestamp The block time, set by the chain, in Go's `time.Time.String()` form.
    /// @param isLatest Whether this is the newest version of its checksum.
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

    /// The Cosmos paging pair. `key`/`nextKey` are a cursor `registries` and the unfiltered
    /// `records` page use. Every other page refuses a key and pages by `offset` alone: raise it
    /// until a page comes back empty. Pin every call of a walk to one block to read one snapshot.
    /// `countTotal` is ignored and only `registries` honours `reverse`. 200 rows at the field
    /// limits cost about 74M gas, past reth's default 50M `eth_call` cap; the default 50 stay
    /// under 17M.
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
    event GrantRole(address indexed caller, uint64 registryId, string checksum, address account, string role);
    event RevokeRole(address indexed caller, uint64 registryId, string checksum, address account, string role);

    function addRegistry(string calldata name, string calldata description, string calldata metadata)
        external
        returns (uint64 registryId);

    function addRecord(Record calldata record) external returns (uint64 recordId);

    /// @notice Sets the status of any version, not only the latest. An admin or editor can change it
    ///         again at any time, so read its history from the `UpdateRecordStatus` events.
    function updateRecordStatus(uint64 registryId, uint64 recordId, uint64 index, string calldata status) external;

    /// @notice With no filter a page can end short or empty with `nextKey` set: send it back, with
    ///         offset 0, until it comes back empty. Records added behind the cursor are missed.
    function records(
        uint64 registryId,
        string calldata checksum,
        uint64 recordId,
        uint64 index,
        PageRequest calldata pagination
    ) external view returns (Record[] memory recordsOut, PageResponse memory paginationOut);

    function registries(uint64 registryId, PageRequest calldata pagination)
        external
        view
        returns (Registry[] memory registriesOut, PageResponse memory paginationOut);

    /// @notice Exact match only: `matchMode` 0 or 1. Prefix (2), suffix (3) and contains (4)
    ///         were a node-local index; on chain they revert and stay an off-chain search.
    ///         The match folds ASCII case, as that index folded every name.
    function registriesByName(string calldata name, uint8 matchMode, PageRequest calldata pagination)
        external
        view
        returns (Registry[] memory registriesOut, PageResponse memory paginationOut);

    function grantRole(uint64 registryId, string calldata checksum, address account, string calldata role) external;

    function revokeRole(uint64 registryId, string calldata checksum, address account, string calldata role) external;
}
