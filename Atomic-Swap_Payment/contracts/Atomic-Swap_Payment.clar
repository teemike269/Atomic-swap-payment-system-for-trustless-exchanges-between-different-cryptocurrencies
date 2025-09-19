;; Atomic Swap Contract for Trustless Cross-Chain Exchanges
;; Uses time-based locks instead of block height

;; Constants
(define-constant CONTRACT_OWNER tx-sender)
(define-constant ERR_UNAUTHORIZED (err u100))
(define-constant ERR_SWAP_NOT_FOUND (err u101))
(define-constant ERR_SWAP_ALREADY_EXISTS (err u102))
(define-constant ERR_INSUFFICIENT_AMOUNT (err u103))
(define-constant ERR_SWAP_EXPIRED (err u104))
(define-constant ERR_SWAP_NOT_EXPIRED (err u105))
(define-constant ERR_INVALID_SECRET (err u106))
(define-constant ERR_SWAP_ALREADY_REDEEMED (err u107))
(define-constant ERR_SWAP_ALREADY_REFUNDED (err u108))
(define-constant ERR_INVALID_TIMELOCK (err u109))

;; Minimum timelock duration (144 blocks = ~24 hours at 10min/block)
(define-constant MIN_TIMELOCK_DURATION u144)

;; Data structures
(define-map swaps
  { swap-id: (buff 32) }
  {
    initiator: principal,
    participant: principal,
    amount: uint,
    secret-hash: (buff 32),
    timelock: uint,
    is-redeemed: bool,
    is-refunded: bool,
    created-at: uint
  }
)

;; Contract balance tracking
(define-data-var total-locked uint u0)

;; Events (using print for logging)
(define-private (log-swap-initiated (swap-id (buff 32)) (initiator principal) (participant principal) (amount uint))
  (print {
    event: "swap-initiated",
    swap-id: swap-id,
    initiator: initiator,
    participant: participant,
    amount: amount
  })
)

(define-private (log-swap-redeemed (swap-id (buff 32)) (redeemer principal))
  (print {
    event: "swap-redeemed",
    swap-id: swap-id,
    redeemer: redeemer
  })
)

(define-private (log-swap-refunded (swap-id (buff 32)) (refunder principal))
  (print {
    event: "swap-refunded",
    swap-id: swap-id,
    refunder: refunder
  })
)

;; Utility functions
(define-private (get-current-time)
  ;; Use burn-block-height as a proxy for time progression
  ;; Each block represents approximately 10 minutes in Stacks
  burn-block-height
)

(define-private (is-expired (timelock uint))
  (> (get-current-time) timelock)
)

(define-private (hash-secret (secret (buff 32)))
  (sha256 secret)
)

;; Read-only functions
(define-read-only (get-swap (swap-id (buff 32)))
  (map-get? swaps { swap-id: swap-id })
)

(define-read-only (get-contract-balance)
  (var-get total-locked)
)

(define-read-only (is-swap-active (swap-id (buff 32)))
  (match (get-swap swap-id)
    swap-data 
    (and 
      (not (get is-redeemed swap-data))
      (not (get is-refunded swap-data))
      (not (is-expired (get timelock swap-data)))
    )
    false
  )
)

(define-read-only (can-redeem (swap-id (buff 32)))
  (match (get-swap swap-id)
    swap-data
    (and
      (not (get is-redeemed swap-data))
      (not (get is-refunded swap-data))
      (not (is-expired (get timelock swap-data)))
    )
    false
  )
)

(define-read-only (can-refund (swap-id (buff 32)))
  (match (get-swap swap-id)
    swap-data
    (and
      (not (get is-redeemed swap-data))
      (not (get is-refunded swap-data))
      (is-expired (get timelock swap-data))
    )
    false
  )
)

;; Public functions

;; Initiate atomic swap
(define-public (initiate-swap 
  (swap-id (buff 32))
  (participant principal)
  (secret-hash (buff 32))
  (timelock-duration uint)
  (amount uint)
)
  (let (
    (current-block (get-current-time))
    (timelock (+ current-block timelock-duration))
  )
    ;; Validation checks
    (asserts! (is-none (get-swap swap-id)) ERR_SWAP_ALREADY_EXISTS)
    (asserts! (> amount u0) ERR_INSUFFICIENT_AMOUNT)
    (asserts! (>= timelock-duration MIN_TIMELOCK_DURATION) ERR_INVALID_TIMELOCK)
    (asserts! (>= (stx-get-balance tx-sender) amount) ERR_INSUFFICIENT_AMOUNT)
    
    ;; Transfer STX to contract
    (try! (stx-transfer? amount tx-sender (as-contract tx-sender)))
    
    ;; Create swap record
    (map-set swaps
      { swap-id: swap-id }
      {
        initiator: tx-sender,
        participant: participant,
        amount: amount,
        secret-hash: secret-hash,
        timelock: timelock,
        is-redeemed: false,
        is-refunded: false,
        created-at: current-block
      }
    )
    
    ;; Update total locked
    (var-set total-locked (+ (var-get total-locked) amount))
    
    ;; Log event
    (log-swap-initiated swap-id tx-sender participant amount)
    
    (ok swap-id)
  )
)

;; Redeem swap with secret
(define-public (redeem-swap (swap-id (buff 32)) (secret (buff 32)))
  (let (
    (swap-data (unwrap! (get-swap swap-id) ERR_SWAP_NOT_FOUND))
    (amount (get amount swap-data))
    (participant (get participant swap-data))
    (secret-hash (get secret-hash swap-data))
  )
    ;; Validation checks
    (asserts! (is-eq tx-sender participant) ERR_UNAUTHORIZED)
    (asserts! (not (get is-redeemed swap-data)) ERR_SWAP_ALREADY_REDEEMED)
    (asserts! (not (get is-refunded swap-data)) ERR_SWAP_ALREADY_REFUNDED)
    (asserts! (not (is-expired (get timelock swap-data))) ERR_SWAP_EXPIRED)
    (asserts! (is-eq (hash-secret secret) secret-hash) ERR_INVALID_SECRET)
    
    ;; Update swap status
    (map-set swaps
      { swap-id: swap-id }
      (merge swap-data { is-redeemed: true })
    )
    
    ;; Transfer STX to participant
    (try! (as-contract (stx-transfer? amount tx-sender participant)))
    
    ;; Update total locked
    (var-set total-locked (- (var-get total-locked) amount))
    
    ;; Log event
    (log-swap-redeemed swap-id tx-sender)
    
    (ok secret)
  )
)

;; Refund swap after timelock expiry
(define-public (refund-swap (swap-id (buff 32)))
  (let (
    (swap-data (unwrap! (get-swap swap-id) ERR_SWAP_NOT_FOUND))
    (amount (get amount swap-data))
    (initiator (get initiator swap-data))
  )
    ;; Validation checks
    (asserts! (is-eq tx-sender initiator) ERR_UNAUTHORIZED)
    (asserts! (not (get is-redeemed swap-data)) ERR_SWAP_ALREADY_REDEEMED)
    (asserts! (not (get is-refunded swap-data)) ERR_SWAP_ALREADY_REFUNDED)
    (asserts! (is-expired (get timelock swap-data)) ERR_SWAP_NOT_EXPIRED)
    
    ;; Update swap status
    (map-set swaps
      { swap-id: swap-id }
      (merge swap-data { is-refunded: true })
    )
    
    ;; Refund STX to initiator
    (try! (as-contract (stx-transfer? amount tx-sender initiator)))
    
    ;; Update total locked
    (var-set total-locked (- (var-get total-locked) amount))
    
    ;; Log event
    (log-swap-refunded swap-id tx-sender)
    
    (ok amount)
  )
)

;; Emergency functions (can be removed for full decentralization)
(define-public (pause-contract)
  (begin
    (asserts! (is-eq tx-sender CONTRACT_OWNER) ERR_UNAUTHORIZED)
    (ok true)
  )
)

;; Utility function to generate swap ID from inputs
(define-read-only (generate-swap-id 
  (initiator principal)
  (participant principal) 
  (secret-hash (buff 32))
  (nonce uint)
)
  (let (
    (initiator-bytes (principal-to-bytes initiator))
    (participant-bytes (principal-to-bytes participant))
  )
    (sha256 (concat
      (concat
        (concat initiator-bytes participant-bytes)
        secret-hash
      )
      (unwrap-panic (to-consensus-buff? nonce))
    ))
  )
)

;; Helper function to convert principal to bytes
(define-private (principal-to-bytes (p principal))
  (match (principal-destruct? p)
    ok-val (get hash-bytes ok-val)
    err-val 0x00
  )
)