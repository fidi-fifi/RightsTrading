# RightsTrading

A Clarity smart contract deployed on the Stacks blockchain that enables a peer-to-peer marketplace for zoning permits. Each permit represents a transferable right to build vertically (additional floors) or expand a specific feature (lot coverage, setback waivers, height limit waivers, density bonuses) on a real-world parcel. The contract handles permit issuance, direct transfers, fixed-price marketplace listings, and an offer system with on-chain STX escrow.

---

## Table of Contents

- [Overview](#overview)
- [Features](#features)
- [Permit Types](#permit-types)
- [Error Reference](#error-reference)
- [Contract Functions](#contract-functions)
  - [Administrative](#administrative)
  - [Permit Issuance and Consumption](#permit-issuance-and-consumption)
  - [Direct Transfers](#direct-transfers)
  - [Marketplace - Fixed-Price Listings](#marketplace---fixed-price-listings)
  - [Marketplace - Offers](#marketplace---offers)
  - [Read-Only Queries](#read-only-queries)
- [Fee Structure](#fee-structure)
- [Data Structures](#data-structures)
- [Installation](#installation)
- [Running Tests](#running-tests)
- [Deployment](#deployment)
- [Security Considerations](#security-considerations)
- [License](#license)

---

## Overview

RightsTrading acts as a zoning authority registry and decentralized marketplace in one contract. The contract owner (acting as the authoritative issuing body, replaceable with a DAO or oracle in production) mints zoning permits to recipients. Once issued, permits may be listed for sale at a fixed price, transferred directly to another principal, or sold via the offer system where a buyer locks STX in escrow until the permit owner accepts or the offer expires.

All marketplace transactions are subject to a 2.5% platform fee retained in the contract and withdrawable by the contract owner.

---

## Features

- **Permit issuance** - Contract owner mints typed zoning permits with configurable units, duration, and transferability.
- **Permit consumption** - Permit holders mark a permit as exercised (used), permanently consuming the right.
- **Direct (free) transfers** - Permit owners may gift or peer-to-peer transfer permits with no fee.
- **Fixed-price marketplace** - List, update, and delist permits; buyers purchase at the posted price in a single transaction.
- **Offer / escrow system** - Any principal may place a time-bounded offer on any permit (listed or unlisted); STX is held in contract escrow until the offer is accepted, cancelled, or expired.
- **Owner index** - An on-chain index maps each principal to their list of permit IDs (up to 50 per owner).
- **Platform fee collection** - A 2.5% fee on all sales accumulates in the contract and is withdrawable by the contract owner.
- **Circuit breaker** - The contract owner can pause all state-changing operations in an emergency.
- **Trade quoting** - A read-only helper returns the exact fee and proceeds breakdown for any gross price before a transaction is submitted.

---

## Permit Types

| Constant | Value | Description |
|---|---|---|
| `PERMIT-TYPE-VERTICAL` | `u1` | Rights to add floors above the current structure |
| `PERMIT-TYPE-COVERAGE` | `u2` | Lot coverage expansion beyond baseline zoning |
| `PERMIT-TYPE-SETBACK` | `u3` | Setback waiver allowing construction closer to property lines |
| `PERMIT-TYPE-HEIGHT` | `u4` | Height limit waiver above the zoned maximum |
| `PERMIT-TYPE-DENSITY` | `u5` | Density bonus granting additional dwelling units |

---

## Error Reference

| Constant | Code | Meaning |
|---|---|---|
| `ERR-NOT-OWNER` | `u100` | Caller is not the contract owner |
| `ERR-NOT-PERMIT-OWNER` | `u101` | Caller does not own the permit |
| `ERR-PERMIT-NOT-FOUND` | `u102` | No permit exists with the given ID |
| `ERR-PERMIT-EXPIRED` | `u103` | Permit has passed its expiry block height |
| `ERR-PERMIT-NOT-LISTED` | `u104` | Permit has no active marketplace listing |
| `ERR-PERMIT-ALREADY-LIST` | `u105` | Permit is already listed; delist before re-listing |
| `ERR-PERMIT-USED` | `u106` | Permit has already been exercised |
| `ERR-INVALID-PRICE` | `u107` | Price is below the 1 STX minimum or zero |
| `ERR-INVALID-DURATION` | `u108` | Duration is zero or exceeds the maximum (~1 year) |
| `ERR-INVALID-TYPE` | `u109` | Permit type constant is not one of the five valid values |
| `ERR-TRANSFER-FAILED` | `u110` | STX transfer failed |
| `ERR-INSUFFICIENT-FUNDS` | `u111` | Caller has insufficient STX balance |
| `ERR-SELF-TRADE` | `u112` | Caller attempted to buy from or offer to themselves |
| `ERR-OFFER-NOT-FOUND` | `u113` | No active offer exists with the given ID |
| `ERR-OFFER-EXPIRED` | `u114` | Offer has passed its expiry block height |
| `ERR-NOT-OFFER-MAKER` | `u115` | Caller is not the buyer who placed the offer |
| `ERR-PAUSED` | `u116` | Contract is currently paused |

---

## Contract Functions

### Administrative

---

#### `set-paused`

```clarity
(define-public (set-paused (paused bool))
```

Pauses or unpauses the contract. When paused, all public state-changing functions revert with `ERR-PAUSED`. Only the contract owner may call this function.

| Parameter | Type | Description |
|---|---|---|
| `paused` | `bool` | `true` to pause, `false` to unpause |

Returns `(ok true)` on success.

---

#### `withdraw-fees`

```clarity
(define-public (withdraw-fees (recipient principal))
```

Transfers the entire accumulated platform fee balance to `recipient`. Only the contract owner may call this function. Reverts with `ERR-INVALID-PRICE` if the balance is zero.

| Parameter | Type | Description |
|---|---|---|
| `recipient` | `principal` | Address that receives the accumulated STX fees |

Returns `(ok true)` on success.

---

### Permit Issuance and Consumption

---

#### `issue-permit`

```clarity
(define-public (issue-permit
    (recipient    principal)
    (permit-type  uint)
    (parcel-id    (string-ascii 64))
    (units        uint)
    (duration     uint)
    (transferable bool))
```

Mints a new zoning permit and assigns it to `recipient`. Only the contract owner may call this function.

| Parameter | Type | Description |
|---|---|---|
| `recipient` | `principal` | Initial holder of the permit |
| `permit-type` | `uint` | One of the five `PERMIT-TYPE-*` constants |
| `parcel-id` | `(string-ascii 64)` | Human-readable identifier for the real-world parcel (e.g., APN or address) |
| `units` | `uint` | Quantity the right covers (e.g., number of floors, square feet of coverage) |
| `duration` | `uint` | Validity in Stacks block heights; `u0` means perpetual; maximum is `u52560` (~1 year) |
| `transferable` | `bool` | When `false`, the permit cannot be sold, listed, or transferred |

Returns `(ok <permit-id>)` where `permit-id` is the newly assigned numeric ID.

---

#### `exercise-permit`

```clarity
(define-public (exercise-permit (permit-id uint))
```

Marks a permit as consumed. The on-chain `used` flag is set to `true` permanently. Only the current permit owner may call this function. A permit cannot be exercised if it is expired or already used.

| Parameter | Type | Description |
|---|---|---|
| `permit-id` | `uint` | ID of the permit to exercise |

Returns `(ok true)` on success.

---

### Direct Transfers

---

#### `transfer-permit`

```clarity
(define-public (transfer-permit (permit-id uint) (new-owner principal))
```

Transfers a permit to `new-owner` at no cost. Requires the permit to be transferable, not used, and not expired. Updates the on-chain ownership index for both the sender and the recipient.

| Parameter | Type | Description |
|---|---|---|
| `permit-id` | `uint` | ID of the permit to transfer |
| `new-owner` | `principal` | Address that will receive the permit |

Returns `(ok true)` on success.

---

### Marketplace - Fixed-Price Listings

---

#### `list-permit`

```clarity
(define-public (list-permit (permit-id uint) (price uint))
```

Creates a marketplace listing for a permit at a fixed asking price in microSTX. The permit must be transferable, unexercised, unexpired, and not already listed. The minimum price is `u1000000` (1 STX).

| Parameter | Type | Description |
|---|---|---|
| `permit-id` | `uint` | ID of the permit to list |
| `price` | `uint` | Asking price in microSTX (minimum 1,000,000) |

Returns `(ok true)` on success.

---

#### `update-listing-price`

```clarity
(define-public (update-listing-price (permit-id uint) (new-price uint))
```

Updates the asking price of an existing listing. Only the seller who created the listing may call this function.

| Parameter | Type | Description |
|---|---|---|
| `permit-id` | `uint` | ID of the listed permit |
| `new-price` | `uint` | Replacement asking price in microSTX (minimum 1,000,000) |

Returns `(ok true)` on success.

---

#### `delist-permit`

```clarity
(define-public (delist-permit (permit-id uint))
```

Removes an active marketplace listing without transferring the permit. Only the seller who created the listing may call this function.

| Parameter | Type | Description |
|---|---|---|
| `permit-id` | `uint` | ID of the permit to delist |

Returns `(ok true)` on success.

---

#### `buy-permit`

```clarity
(define-public (buy-permit (permit-id uint))
```

Purchases a listed permit at its current asking price. The buyer sends the full listing price; the contract routes the seller's net proceeds (price minus 2.5% fee) to the seller and retains the fee. Ownership records are updated atomically. The listing is deleted on success.

| Parameter | Type | Description |
|---|---|---|
| `permit-id` | `uint` | ID of the listed permit to purchase |

The caller must hold sufficient STX to cover the full listing price. Reverts with `ERR-SELF-TRADE` if the buyer is the current seller.

Returns `(ok true)` on success.

---

### Marketplace - Offers

---

#### `make-offer`

```clarity
(define-public (make-offer
    (permit-id uint)
    (amount    uint)
    (duration  uint))
```

Places a time-bounded offer on any permit (listed or unlisted). The offered amount in microSTX is immediately transferred from the buyer's wallet into contract escrow. The offer remains active until accepted, cancelled, or its expiry block height is reached.

| Parameter | Type | Description |
|---|---|---|
| `permit-id` | `uint` | ID of the permit the offer targets |
| `amount` | `uint` | Offered price in microSTX (minimum 1,000,000) |
| `duration` | `uint` | Offer validity in Stacks block heights (must be greater than zero) |

Returns `(ok <offer-id>)` where `offer-id` is the newly assigned numeric ID.

---

#### `accept-offer`

```clarity
(define-public (accept-offer (offer-id uint))
```

Called by the permit owner to accept an active, unexpired offer. The contract releases the escrowed STX: net proceeds (offered amount minus 2.5% fee) are sent to the seller, and the fee is added to the accumulated balance. Permit ownership is transferred to the buyer, any existing listing is removed, and the offer is marked inactive.

| Parameter | Type | Description |
|---|---|---|
| `offer-id` | `uint` | ID of the offer to accept |

Returns `(ok true)` on success.

---

#### `cancel-offer`

```clarity
(define-public (cancel-offer (offer-id uint))
```

Called by the offer maker to cancel an active offer and reclaim the escrowed STX. Cancellation is available at any time while the offer is active, regardless of whether it has expired.

| Parameter | Type | Description |
|---|---|---|
| `offer-id` | `uint` | ID of the offer to cancel |

Returns `(ok true)` on success.

---

### Read-Only Queries

---

#### `get-permit`

```clarity
(define-read-only (get-permit (permit-id uint))
```

Returns the full permit record as `(some { owner, permit-type, parcel-id, units, issued-at, expires-at, used, transferable })` or `none` if not found.

---

#### `get-listing`

```clarity
(define-read-only (get-listing (permit-id uint))
```

Returns the active listing record as `(some { seller, price, listed-at })` or `none` if the permit is not listed.

---

#### `get-offer`

```clarity
(define-read-only (get-offer (offer-id uint))
```

Returns the offer record as `(some { permit-id, buyer, amount, expires-at, active })` or `none` if not found.

---

#### `get-owner-permits`

```clarity
(define-read-only (get-owner-permits (owner principal))
```

Returns `{ permit-ids: (list 50 uint) }` containing all permit IDs currently attributed to `owner`. Returns an empty list if the owner holds no permits.

---

#### `get-permit-count`

```clarity
(define-read-only (get-permit-count)
```

Returns the total number of permits ever issued as a `uint`.

---

#### `get-offer-count`

```clarity
(define-read-only (get-offer-count)
```

Returns the total number of offers ever created as a `uint`.

---

#### `get-accumulated-fees`

```clarity
(define-read-only (get-accumulated-fees)
```

Returns the current unwithdawn platform fee balance in microSTX.

---

#### `is-paused`

```clarity
(define-read-only (is-paused)
```

Returns `true` if the contract is currently paused, `false` otherwise.

---

#### `is-permit-valid`

```clarity
(define-read-only (is-permit-valid (permit-id uint))
```

Returns `true` if the permit exists, has not been exercised, and has not expired. Returns `false` in all other cases including a missing permit ID.

---

#### `quote-trade`

```clarity
(define-read-only (quote-trade (price uint))
```

Returns a breakdown tuple for a hypothetical trade at the given gross price:

```
{
  gross-price:     uint,  ;; the input price
  platform-fee:    uint,  ;; 2.5% of gross-price
  seller-proceeds: uint   ;; gross-price minus platform-fee
}
```

Useful for front-end applications to display expected proceeds before submitting a transaction.

---

#### `permit-type-label`

```clarity
(define-read-only (permit-type-label (permit-type uint))
```

Returns an ASCII string label for a given permit type constant:

| Input | Output |
|---|---|
| `u1` | `"vertical-floors"` |
| `u2` | `"lot-coverage"` |
| `u3` | `"setback-waiver"` |
| `u4` | `"height-limit-waiver"` |
| `u5` | `"density-bonus"` |
| any other | `"unknown"` |

---

## Fee Structure

| Parameter | Value |
|---|---|
| Platform fee | 2.5% of gross sale price |
| Fee basis points | `250` out of `10000` |
| Minimum listing/offer price | 1,000,000 microSTX (1 STX) |
| Fee destination | Contract escrow, withdrawable by contract owner |

The fee is deducted from the sale price before the seller receives proceeds. Buyers pay the full listed or offered amount; sellers receive the net amount.

---

## Data Structures

### `permits` map

| Field | Type | Description |
|---|---|---|
| `owner` | `principal` | Current holder |
| `permit-type` | `uint` | One of the five type constants |
| `parcel-id` | `(string-ascii 64)` | Real-world parcel identifier |
| `units` | `uint` | Quantity of the right |
| `issued-at` | `uint` | Block height at issuance |
| `expires-at` | `uint` | Expiry block height; `0` means no expiry |
| `used` | `bool` | `true` once exercised |
| `transferable` | `bool` | `false` locks the permit to the original holder |

### `listings` map

| Field | Type | Description |
|---|---|---|
| `seller` | `principal` | Address that created the listing |
| `price` | `uint` | Asking price in microSTX |
| `listed-at` | `uint` | Block height when listed |

### `offers` map

| Field | Type | Description |
|---|---|---|
| `permit-id` | `uint` | Target permit |
| `buyer` | `principal` | Address that placed the offer |
| `amount` | `uint` | Escrowed amount in microSTX |
| `expires-at` | `uint` | Expiry block height |
| `active` | `bool` | `false` once accepted or cancelled |

### `owner-permits` index

Maps each `principal` to a list of up to 50 permit IDs they currently hold. This list is updated on every issuance, transfer, and marketplace sale.

---

## Installation

### Prerequisites

- [Clarinet](https://github.com/hirosystems/clarinet) v2.0 or later
- Node.js 18 or later (for the Clarinet JavaScript test SDK, optional)
- [Stacks CLI](https://docs.hiro.so/get-started/command-line-tools) (for mainnet / testnet deployment)

### Clone and initialize

```bash
git clone https://github.com/your-org/rights-trading.git
cd rights-trading
```

### Create a Clarinet project (if starting from scratch)

```bash
clarinet new rights-trading
cd rights-trading
```

### Add the contract

Copy `RightsTrading.clar` into the `contracts/` directory:

```bash
cp /path/to/RightsTrading.clar contracts/RightsTrading.clar
```

Register the contract in `Clarinet.toml`:

```toml
[contracts.RightsTrading]
path = "contracts/RightsTrading.clar"
clarity_version = 2
epoch = "2.5"
```

### Verify the project

```bash
clarinet check
```

A successful check produces no errors and reports the contract as valid.

---

## Running Tests

Clarinet ships with a REPL and a Deno-based unit test framework.

### Interactive REPL

```bash
clarinet console
```

Example session:

```clarity
;; Issue a vertical permit to a test address
(contract-call? .RightsTrading issue-permit
  'ST1PQHQKV0RJXZFY1DGX8MNSNYVE3VGZJSRCBGD7R
  u1
  "APN-123-456-789"
  u3
  u1000
  true)

;; Query the permit
(contract-call? .RightsTrading get-permit u1)

;; Get a trade quote for 10 STX
(contract-call? .RightsTrading quote-trade u10000000)
```

### Automated unit tests

Place test files in the `tests/` directory following Clarinet's Deno test conventions:

```bash
clarinet test
```

To run a single test file:

```bash
clarinet test tests/rights-trading_test.ts
```

---

## Deployment

### Testnet deployment

1. Configure your testnet deployer wallet in `settings/Testnet.toml`:

```toml
[accounts.deployer]
mnemonic = "your twenty four word mnemonic phrase here ..."
```

2. Fund the deployer address with testnet STX from the [Stacks testnet faucet](https://explorer.hiro.so/sandbox/faucet?chain=testnet).

3. Deploy using Clarinet:

```bash
clarinet deployments generate --testnet
clarinet deployments apply --testnet
```

The CLI will output the contract address in the form `ST<deployer-address>.RightsTrading`.

### Mainnet deployment

1. Configure your mainnet deployer wallet in `settings/Mainnet.toml` (never commit this file to version control):

```toml
[accounts.deployer]
mnemonic = "your twenty four word mnemonic phrase here ..."
```

2. Ensure the deployer address holds enough STX to cover the contract deployment fee (contract size in bytes x current fee rate).

3. Generate and review the deployment plan:

```bash
clarinet deployments generate --mainnet
```

4. Apply the deployment:

```bash
clarinet deployments apply --mainnet
```

5. Verify deployment on the [Stacks Explorer](https://explorer.hiro.so).

### Post-deployment steps

After deployment the `CONTRACT-OWNER` constant is permanently bound to the deployer's `tx-sender` address at the time of deployment. No migration is possible, so ensure the deployer key is the intended administrative key.

Recommended first actions after deployment:

1. Verify `(contract-call? .RightsTrading is-paused)` returns `false`.
2. Issue a test permit to a controlled address and confirm the ownership index is populated.
3. Perform a test listing and purchase on testnet before going to mainnet.
4. Document and secure the deployer private key; it is the only key capable of issuing permits, pausing the contract, and withdrawing fees.

---

## Security Considerations

- **Contract owner key custody** - The deployer address controls permit issuance, emergency pause, and fee withdrawal. Compromise of this key compromises the entire system. Consider replacing single-key ownership with a multi-sig or DAO contract in production.
- **Owner index capacity** - The `owner-permits` index holds a maximum of 50 permit IDs per principal. Appending a 51st permit will cause `unwrap-panic` and revert the transaction. Applications should track this limit and avoid issuing more than 50 permits to a single address without an index migration strategy.
- **Offer expiry is passive** - Expired offers are not automatically cleaned up; the escrowed STX remains locked until the buyer calls `cancel-offer`. Front-end applications should surface expiry status clearly and prompt buyers to cancel stale offers.
- **No partial fills** - Each offer is all-or-nothing. There is no mechanism for fractional purchase of `units`.
- **Permit duration ceiling** - The maximum duration of approximately one year (52,560 blocks at a 10-minute target) is enforced on issuance but block times can vary. Plan expiry block heights accordingly.
- **Re-entrancy** - Clarity's execution model does not support re-entrancy; inter-contract calls cannot loop back into this contract mid-execution.
- **Fee rounding** - The fee calculation uses integer division (`/`), which truncates. For very low prices close to the 1 STX minimum the effective fee rate may be slightly below 2.5%. This is by design.

---

## License

This project is released under the MIT License. See `LICENSE` for details.