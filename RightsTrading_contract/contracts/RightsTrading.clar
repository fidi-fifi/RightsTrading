;; RightsTrading.clar
;; Buy and sell zoning permits for vertical building or feature expansion.
;; Each permit represents a transferable right to build vertically (floors)
;; or expand a feature (lot coverage, setback waivers, etc.) on a parcel.

;; ---------------------------------------------------------------------------
;; Constants
;; ---------------------------------------------------------------------------

(define-constant CONTRACT-OWNER tx-sender)

(define-constant ERR-NOT-OWNER           (err u100))
(define-constant ERR-NOT-PERMIT-OWNER    (err u101))
(define-constant ERR-PERMIT-NOT-FOUND    (err u102))
(define-constant ERR-PERMIT-EXPIRED      (err u103))
(define-constant ERR-PERMIT-NOT-LISTED   (err u104))
(define-constant ERR-PERMIT-ALREADY-LIST (err u105))
(define-constant ERR-PERMIT-USED         (err u106))
(define-constant ERR-INVALID-PRICE       (err u107))
(define-constant ERR-INVALID-DURATION    (err u108))
(define-constant ERR-INVALID-TYPE        (err u109))
(define-constant ERR-TRANSFER-FAILED     (err u110))
(define-constant ERR-INSUFFICIENT-FUNDS  (err u111))
(define-constant ERR-SELF-TRADE          (err u112))
(define-constant ERR-OFFER-NOT-FOUND     (err u113))
(define-constant ERR-OFFER-EXPIRED       (err u114))
(define-constant ERR-NOT-OFFER-MAKER     (err u115))
(define-constant ERR-PAUSED              (err u116))

;; Permit types
(define-constant PERMIT-TYPE-VERTICAL  u1)  ;; rights to add floors
(define-constant PERMIT-TYPE-COVERAGE  u2)  ;; lot coverage expansion
(define-constant PERMIT-TYPE-SETBACK   u3)  ;; setback waiver
(define-constant PERMIT-TYPE-HEIGHT    u4)  ;; height limit waiver
(define-constant PERMIT-TYPE-DENSITY   u5)  ;; density bonus

;; Fee basis points (2.5% platform fee)
(define-constant FEE-BPS u250)
(define-constant BPS-DENOM u10000)

;; Minimum listing price in microSTX
(define-constant MIN-PRICE u1000000) ;; 1 STX

;; Maximum permit duration in blocks (~1 year at ~10 min/block)
(define-constant MAX-DURATION u52560)

;; ---------------------------------------------------------------------------
;; Data variables
;; ---------------------------------------------------------------------------

(define-data-var permit-nonce uint u0)
(define-data-var offer-nonce  uint u0)
(define-data-var contract-paused bool false)
(define-data-var accumulated-fees uint u0)

;; Used by the filter helper to carry the permit-id to exclude
(define-data-var filter-target-id uint u0)

;; ---------------------------------------------------------------------------
;; Data maps
;; ---------------------------------------------------------------------------

;; Core permit record
(define-map permits
  { permit-id: uint }
  {
    owner:        principal,
    permit-type:  uint,              ;; one of the PERMIT-TYPE-* constants
    parcel-id:    (string-ascii 64), ;; identifier of the real-world parcel
    units:        uint,              ;; e.g. number of floors, sq-ft of coverage
    issued-at:    uint,              ;; stacks-block-height at issuance
    expires-at:   uint,              ;; stacks-block-height of expiry (0 = no expiry)
    used:         bool,              ;; true once the permit has been exercised
    transferable: bool               ;; false locks the permit to the original owner
  }
)

;; Marketplace listings
(define-map listings
  { permit-id: uint }
  {
    seller:    principal,
    price:     uint,   ;; asking price in microSTX
    listed-at: uint    ;; stacks-block-height when listed
  }
)

;; Buyer offers on a specific permit
(define-map offers
  { offer-id: uint }
  {
    permit-id:  uint,
    buyer:      principal,
    amount:     uint,   ;; offered price in microSTX
    expires-at: uint,   ;; stacks-block-height of offer expiry
    active:     bool
  }
)

;; Index: owner -> list of permit IDs (up to 50 per owner)
(define-map owner-permits
  { owner: principal }
  { permit-ids: (list 50 uint) }
)

;; ---------------------------------------------------------------------------
;; Private helpers
;; ---------------------------------------------------------------------------

(define-private (is-valid-type (t uint))
  (or (is-eq t PERMIT-TYPE-VERTICAL)
      (is-eq t PERMIT-TYPE-COVERAGE)
      (is-eq t PERMIT-TYPE-SETBACK)
      (is-eq t PERMIT-TYPE-HEIGHT)
      (is-eq t PERMIT-TYPE-DENSITY)))

(define-private (calc-fee (amount uint))
  (/ (* amount FEE-BPS) BPS-DENOM))

(define-private (is-expired (expires-at uint))
  (if (is-eq expires-at u0)
    false
    (>= stacks-block-height expires-at)))

(define-private (not-matching-pid (pid uint))
  (not (is-eq pid (var-get filter-target-id))))

(define-private (append-permit-to-owner (owner principal) (pid uint))
  (let ((current (default-to { permit-ids: (list) }
                   (map-get? owner-permits { owner: owner }))))
    (map-set owner-permits
      { owner: owner }
      { permit-ids: (unwrap-panic
                      (as-max-len?
                        (append (get permit-ids current) pid)
                        u50)) })))

(define-private (remove-permit-from-owner (owner principal) (pid uint))
  (let ((current (default-to { permit-ids: (list) }
                   (map-get? owner-permits { owner: owner }))))
    (var-set filter-target-id pid)
    (map-set owner-permits
      { owner: owner }
      { permit-ids: (filter not-matching-pid
                            (get permit-ids current)) })))

;; ---------------------------------------------------------------------------
;; Administrative functions
;; ---------------------------------------------------------------------------

;; Pause or unpause the contract (owner only)
(define-public (set-paused (paused bool))
  (begin
    (asserts! (is-eq tx-sender CONTRACT-OWNER) ERR-NOT-OWNER)
    (ok (var-set contract-paused paused))))

;; Withdraw accumulated platform fees to a recipient (owner only)
(define-public (withdraw-fees (recipient principal))
  (let ((amount (var-get accumulated-fees)))
    (asserts! (is-eq tx-sender CONTRACT-OWNER) ERR-NOT-OWNER)
    (asserts! (> amount u0) ERR-INVALID-PRICE)
    (var-set accumulated-fees u0)
    (as-contract (stx-transfer? amount tx-sender recipient))))

;; ---------------------------------------------------------------------------
;; Permit issuance
;; ---------------------------------------------------------------------------

;; Issue a new zoning permit.
;; Only the contract owner (acting as the zoning authority) may call this.
;; In a production system this would be gated by a DAO vote or oracle approval.
;;
;; Parameters:
;;   recipient    - the initial permit holder
;;   permit-type  - one of the PERMIT-TYPE-* constants
;;   parcel-id    - ASCII identifier for the real-world parcel
;;   units        - quantity of the right (floors, sq-ft, etc.)
;;   duration     - validity in blocks (0 = perpetual, max MAX-DURATION)
;;   transferable - whether the permit can be sold or gifted
(define-public (issue-permit
    (recipient    principal)
    (permit-type  uint)
    (parcel-id    (string-ascii 64))
    (units        uint)
    (duration     uint)
    (transferable bool))
  (let ((pid        (+ (var-get permit-nonce) u1))
        (expires-at (if (is-eq duration u0)
                      u0
                      (+ stacks-block-height duration))))
    (asserts! (not (var-get contract-paused)) ERR-PAUSED)
    (asserts! (is-eq tx-sender CONTRACT-OWNER) ERR-NOT-OWNER)
    (asserts! (is-valid-type permit-type) ERR-INVALID-TYPE)
    (asserts! (> units u0) ERR-INVALID-DURATION)
    (asserts! (<= duration MAX-DURATION) ERR-INVALID-DURATION)
    (var-set permit-nonce pid)
    (map-set permits
      { permit-id: pid }
      {
        owner:        recipient,
        permit-type:  permit-type,
        parcel-id:    parcel-id,
        units:        units,
        issued-at:    stacks-block-height,
        expires-at:   expires-at,
        used:         false,
        transferable: transferable
      })
    (append-permit-to-owner recipient pid)
    (ok pid)))

;; Mark a permit as exercised (consumed). Only the current permit owner may do this.
(define-public (exercise-permit (permit-id uint))
  (let ((permit (unwrap! (map-get? permits { permit-id: permit-id })
                          ERR-PERMIT-NOT-FOUND)))
    (asserts! (not (var-get contract-paused)) ERR-PAUSED)
    (asserts! (is-eq tx-sender (get owner permit)) ERR-NOT-PERMIT-OWNER)
    (asserts! (not (get used permit)) ERR-PERMIT-USED)
    (asserts! (not (is-expired (get expires-at permit))) ERR-PERMIT-EXPIRED)
    (ok (map-set permits
          { permit-id: permit-id }
          (merge permit { used: true })))))

;; ---------------------------------------------------------------------------
;; Direct transfers
;; ---------------------------------------------------------------------------

;; Transfer a permit to a new owner at no cost (gift / peer-to-peer transfer)
(define-public (transfer-permit (permit-id uint) (new-owner principal))
  (let ((permit (unwrap! (map-get? permits { permit-id: permit-id })
                          ERR-PERMIT-NOT-FOUND)))
    (asserts! (not (var-get contract-paused)) ERR-PAUSED)
    (asserts! (is-eq tx-sender (get owner permit)) ERR-NOT-PERMIT-OWNER)
    (asserts! (get transferable permit) ERR-NOT-PERMIT-OWNER)
    (asserts! (not (get used permit)) ERR-PERMIT-USED)
    (asserts! (not (is-expired (get expires-at permit))) ERR-PERMIT-EXPIRED)
    (remove-permit-from-owner tx-sender permit-id)
    (append-permit-to-owner new-owner permit-id)
    (ok (map-set permits
          { permit-id: permit-id }
          (merge permit { owner: new-owner })))))

;; ---------------------------------------------------------------------------
;; Marketplace - Fixed-price listings
;; ---------------------------------------------------------------------------

;; List a permit for sale at a fixed price in microSTX
(define-public (list-permit (permit-id uint) (price uint))
  (let ((permit (unwrap! (map-get? permits { permit-id: permit-id })
                          ERR-PERMIT-NOT-FOUND)))
    (asserts! (not (var-get contract-paused)) ERR-PAUSED)
    (asserts! (is-eq tx-sender (get owner permit)) ERR-NOT-PERMIT-OWNER)
    (asserts! (get transferable permit) ERR-NOT-PERMIT-OWNER)
    (asserts! (not (get used permit)) ERR-PERMIT-USED)
    (asserts! (not (is-expired (get expires-at permit))) ERR-PERMIT-EXPIRED)
    (asserts! (is-none (map-get? listings { permit-id: permit-id }))
              ERR-PERMIT-ALREADY-LIST)
    (asserts! (>= price MIN-PRICE) ERR-INVALID-PRICE)
    (ok (map-set listings
          { permit-id: permit-id }
          {
            seller:    tx-sender,
            price:     price,
            listed-at: stacks-block-height
          }))))

;; Update the asking price of an active listing
(define-public (update-listing-price (permit-id uint) (new-price uint))
  (let ((listing (unwrap! (map-get? listings { permit-id: permit-id })
                           ERR-PERMIT-NOT-LISTED)))
    (asserts! (not (var-get contract-paused)) ERR-PAUSED)
    (asserts! (is-eq tx-sender (get seller listing)) ERR-NOT-PERMIT-OWNER)
    (asserts! (>= new-price MIN-PRICE) ERR-INVALID-PRICE)
    (ok (map-set listings
          { permit-id: permit-id }
          (merge listing { price: new-price })))))

;; Remove a permit listing from the marketplace
(define-public (delist-permit (permit-id uint))
  (let ((listing (unwrap! (map-get? listings { permit-id: permit-id })
                           ERR-PERMIT-NOT-LISTED)))
    (asserts! (not (var-get contract-paused)) ERR-PAUSED)
    (asserts! (is-eq tx-sender (get seller listing)) ERR-NOT-PERMIT-OWNER)
    (ok (map-delete listings { permit-id: permit-id }))))

;; Buy a listed permit at the current asking price
(define-public (buy-permit (permit-id uint))
  (let (
    (listing  (unwrap! (map-get? listings { permit-id: permit-id })
                        ERR-PERMIT-NOT-LISTED))
    (permit   (unwrap! (map-get? permits { permit-id: permit-id })
                        ERR-PERMIT-NOT-FOUND))
    (price    (get price listing))
    (seller   (get seller listing))
    (fee      (calc-fee price))
    (proceeds (- price fee))
  )
    (asserts! (not (var-get contract-paused)) ERR-PAUSED)
    (asserts! (not (is-eq tx-sender seller)) ERR-SELF-TRADE)
    (asserts! (not (get used permit)) ERR-PERMIT-USED)
    (asserts! (not (is-expired (get expires-at permit))) ERR-PERMIT-EXPIRED)
    ;; Buyer pays seller (proceeds) and contract (fee)
    (try! (stx-transfer? proceeds tx-sender seller))
    (try! (stx-transfer? fee tx-sender (as-contract tx-sender)))
    (var-set accumulated-fees (+ (var-get accumulated-fees) fee))
    ;; Update ownership records
    (remove-permit-from-owner seller permit-id)
    (append-permit-to-owner tx-sender permit-id)
    (map-set permits
      { permit-id: permit-id }
      (merge permit { owner: tx-sender }))
    (map-delete listings { permit-id: permit-id })
    (ok true)))

;; ---------------------------------------------------------------------------
;; Marketplace - Offers (escrowed bids)
;; ---------------------------------------------------------------------------

;; Make an offer on any permit (listed or unlisted), locking STX in escrow
(define-public (make-offer
    (permit-id uint)
    (amount    uint)
    (duration  uint))   ;; offer validity in blocks
  (let (
    (permit (unwrap! (map-get? permits { permit-id: permit-id })
                      ERR-PERMIT-NOT-FOUND))
    (oid    (+ (var-get offer-nonce) u1))
    (exp    (+ stacks-block-height duration))
  )
    (asserts! (not (var-get contract-paused)) ERR-PAUSED)
    (asserts! (not (is-eq tx-sender (get owner permit))) ERR-SELF-TRADE)
    (asserts! (not (get used permit)) ERR-PERMIT-USED)
    (asserts! (not (is-expired (get expires-at permit))) ERR-PERMIT-EXPIRED)
    (asserts! (>= amount MIN-PRICE) ERR-INVALID-PRICE)
    (asserts! (> duration u0) ERR-INVALID-DURATION)
    ;; Lock buyer STX in contract escrow
    (try! (stx-transfer? amount tx-sender (as-contract tx-sender)))
    (var-set offer-nonce oid)
    (map-set offers
      { offer-id: oid }
      {
        permit-id:  permit-id,
        buyer:      tx-sender,
        amount:     amount,
        expires-at: exp,
        active:     true
      })
    (ok oid)))

;; Accept an offer - the permit owner calls this to sell at the offered price
(define-public (accept-offer (offer-id uint))
  (let (
    (offer    (unwrap! (map-get? offers { offer-id: offer-id })
                        ERR-OFFER-NOT-FOUND))
    (permit   (unwrap! (map-get? permits { permit-id: (get permit-id offer) })
                        ERR-PERMIT-NOT-FOUND))
    (amount   (get amount offer))
    (buyer    (get buyer offer))
    (seller   tx-sender)
    (fee      (calc-fee amount))
    (proceeds (- amount fee))
    (pid      (get permit-id offer))
  )
    (asserts! (not (var-get contract-paused)) ERR-PAUSED)
    (asserts! (get active offer) ERR-OFFER-NOT-FOUND)
    (asserts! (not (is-expired (get expires-at offer))) ERR-OFFER-EXPIRED)
    (asserts! (is-eq seller (get owner permit)) ERR-NOT-PERMIT-OWNER)
    (asserts! (get transferable permit) ERR-NOT-PERMIT-OWNER)
    (asserts! (not (get used permit)) ERR-PERMIT-USED)
    (asserts! (not (is-expired (get expires-at permit))) ERR-PERMIT-EXPIRED)
    ;; Release escrow: proceeds to seller, fee stays in contract
    (try! (as-contract (stx-transfer? proceeds tx-sender seller)))
    (var-set accumulated-fees (+ (var-get accumulated-fees) fee))
    ;; Transfer permit ownership
    (remove-permit-from-owner seller pid)
    (append-permit-to-owner buyer pid)
    (map-set permits
      { permit-id: pid }
      (merge permit { owner: buyer }))
    ;; Remove any active listing for this permit
    (map-delete listings { permit-id: pid })
    ;; Deactivate the accepted offer
    (map-set offers
      { offer-id: offer-id }
      (merge offer { active: false }))
    (ok true)))

;; Cancel an offer and reclaim escrowed STX - only the offer maker may call this
(define-public (cancel-offer (offer-id uint))
  (let ((offer (unwrap! (map-get? offers { offer-id: offer-id })
                         ERR-OFFER-NOT-FOUND)))
    (asserts! (not (var-get contract-paused)) ERR-PAUSED)
    (asserts! (is-eq tx-sender (get buyer offer)) ERR-NOT-OFFER-MAKER)
    (asserts! (get active offer) ERR-OFFER-NOT-FOUND)
    ;; Refund escrowed STX to the buyer
    (try! (as-contract (stx-transfer? (get amount offer) tx-sender (get buyer offer))))
    (map-set offers
      { offer-id: offer-id }
      (merge offer { active: false }))
    (ok true)))

;; ---------------------------------------------------------------------------
;; Read-only functions
;; ---------------------------------------------------------------------------

(define-read-only (get-permit (permit-id uint))
  (map-get? permits { permit-id: permit-id }))

(define-read-only (get-listing (permit-id uint))
  (map-get? listings { permit-id: permit-id }))

(define-read-only (get-offer (offer-id uint))
  (map-get? offers { offer-id: offer-id }))

(define-read-only (get-owner-permits (owner principal))
  (default-to { permit-ids: (list) }
    (map-get? owner-permits { owner: owner })))

(define-read-only (get-permit-count)
  (var-get permit-nonce))

(define-read-only (get-offer-count)
  (var-get offer-nonce))

(define-read-only (get-accumulated-fees)
  (var-get accumulated-fees))

(define-read-only (is-paused)
  (var-get contract-paused))

;; Returns true if a permit is currently valid (not expired and not used)
(define-read-only (is-permit-valid (permit-id uint))
  (match (map-get? permits { permit-id: permit-id })
    permit (and (not (get used permit))
                (not (is-expired (get expires-at permit))))
    false))

;; Returns the STX breakdown for a given gross trade price
(define-read-only (quote-trade (price uint))
  (let ((fee (calc-fee price)))
    {
      gross-price:     price,
      platform-fee:    fee,
      seller-proceeds: (- price fee)
    }))

;; Returns an ASCII label for a given permit type constant
(define-read-only (permit-type-label (permit-type uint))
  (if (is-eq permit-type PERMIT-TYPE-VERTICAL) "vertical-floors"
  (if (is-eq permit-type PERMIT-TYPE-COVERAGE) "lot-coverage"
  (if (is-eq permit-type PERMIT-TYPE-SETBACK)  "setback-waiver"
  (if (is-eq permit-type PERMIT-TYPE-HEIGHT)   "height-limit-waiver"
  (if (is-eq permit-type PERMIT-TYPE-DENSITY)  "density-bonus"
  "unknown"))))))
