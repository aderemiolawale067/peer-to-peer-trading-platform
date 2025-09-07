;; trading-escrow
;; A comprehensive escrow system for secure peer-to-peer trading
;; Handles asset custody, trade execution, and dispute resolution

;; constants
(define-constant CONTRACT-OWNER tx-sender)
(define-constant ERR-UNAUTHORIZED (err u200))
(define-constant ERR-TRADE-NOT-FOUND (err u201))
(define-constant ERR-INVALID-AMOUNT (err u202))
(define-constant ERR-TRADE-EXPIRED (err u203))
(define-constant ERR-TRADE-ALREADY-EXECUTED (err u204))
(define-constant ERR-INSUFFICIENT-FUNDS (err u205))
(define-constant ERR-INVALID-PARTICIPANT (err u206))
(define-constant ERR-TRADE-NOT-READY (err u207))
(define-constant ERR-DISPUTE-ACTIVE (err u208))
(define-constant ERR-INVALID-STATE (err u209))
(define-constant ERR-BLACKLISTED-USER (err u210))

(define-constant MIN-TRADE-AMOUNT u1000000) ;; 1 STX minimum
(define-constant MAX-TRADE-DURATION u144) ;; 144 blocks (~24 hours)
(define-constant DISPUTE-WINDOW u1008) ;; 1008 blocks (~7 days)
(define-constant PLATFORM-FEE-BASIS-POINTS u25) ;; 0.25%

;; Trade states
(define-constant STATE-CREATED u1)
(define-constant STATE-FUNDED u2)
(define-constant STATE-ACTIVE u3)
(define-constant STATE-COMPLETED u4)
(define-constant STATE-CANCELLED u5)
(define-constant STATE-DISPUTED u6)
(define-constant STATE-RESOLVED u7)

;; data vars
(define-data-var next-trade-id uint u1)
(define-data-var total-trades uint u0)
(define-data-var total-volume uint u0)
(define-data-var platform-fees-collected uint u0)
(define-data-var dispute-resolver principal tx-sender)

;; data maps
(define-map trades
  uint
  {
    trade-id: uint,
    initiator: principal,
    counterparty: principal,
    amount: uint,
    collateral-amount: uint,
    expiry-block: uint,
    state: uint,
    created-at: uint,
    funded-at: uint,
    completed-at: uint,
    trade-terms: (string-ascii 500),
    initiator-confirmed: bool,
    counterparty-confirmed: bool
  }
)

(define-map trade-funds
  uint
  {
    initiator-deposited: uint,
    counterparty-deposited: uint,
    platform-fee: uint,
    total-held: uint
  }
)

(define-map trade-participants
  { trade-id: uint, participant: principal }
  {
    role: (string-ascii 20),
    deposit-amount: uint,
    confirmed: bool,
    reputation-locked: bool
  }
)

(define-map trade-messages
  { trade-id: uint, message-id: uint }
  {
    sender: principal,
    message: (string-ascii 500),
    timestamp: uint,
    is-system: bool
  }
)

(define-map user-trade-stats
  principal
  {
    total-trades: uint,
    completed-trades: uint,
    cancelled-trades: uint,
    disputed-trades: uint,
    total-volume: uint,
    average-trade-size: uint
  }
)

(define-map trade-disputes
  uint
  {
    disputed-by: principal,
    dispute-reason: (string-ascii 500),
    dispute-timestamp: uint,
    resolution: (string-ascii 500),
    resolved-at: uint,
    resolver: principal,
    resolution-in-favor: principal
  }
)

;; public functions

;; Create a new trade offer
(define-public (create-trade (counterparty principal) (amount uint) (collateral-amount uint) (duration uint) (terms (string-ascii 500)))
  (let (
    (trade-id (var-get next-trade-id))
    (caller tx-sender)
    (expiry-block (+ u1000 (if (< duration MAX-TRADE-DURATION) duration MAX-TRADE-DURATION)))
    (current-block u1000)
  )
    (asserts! (>= amount MIN-TRADE-AMOUNT) ERR-INVALID-AMOUNT)
    (asserts! (not (is-eq caller counterparty)) ERR-INVALID-PARTICIPANT)
    (asserts! (> duration u0) ERR-INVALID-AMOUNT)
    
    ;; Create trade record
    (map-set trades trade-id {
      trade-id: trade-id,
      initiator: caller,
      counterparty: counterparty,
      amount: amount,
      collateral-amount: collateral-amount,
      expiry-block: expiry-block,
      state: STATE-CREATED,
      created-at: current-block,
      funded-at: u0,
      completed-at: u0,
      trade-terms: terms,
      initiator-confirmed: false,
      counterparty-confirmed: false
    })
    
    ;; Initialize trade funds
    (map-set trade-funds trade-id {
      initiator-deposited: u0,
      counterparty-deposited: u0,
      platform-fee: (calculate-platform-fee amount),
      total-held: u0
    })
    
    ;; Set up participants
    (map-set trade-participants { trade-id: trade-id, participant: caller } {
      role: "initiator",
      deposit-amount: u0,
      confirmed: false,
      reputation-locked: false
    })
    
    (map-set trade-participants { trade-id: trade-id, participant: counterparty } {
      role: "counterparty",
      deposit-amount: u0,
      confirmed: false,
      reputation-locked: false
    })
    
    ;; Update counters
    (var-set next-trade-id (+ trade-id u1))
    (var-set total-trades (+ (var-get total-trades) u1))
    
    ;; Add system message
    (add-trade-message trade-id "Trade created" true)
    
    (ok trade-id)
  )
)

;; Deposit funds to escrow
(define-public (deposit-funds (trade-id uint))
  (let (
    (trade (unwrap! (map-get? trades trade-id) ERR-TRADE-NOT-FOUND))
    (caller tx-sender)
    (deposit-amount (if (is-eq caller (get initiator trade))
                      (+ (get amount trade) (get collateral-amount trade))
                      (get collateral-amount trade)))
    (current-block u1000)
  )
    (asserts! (< current-block (get expiry-block trade)) ERR-TRADE-EXPIRED)
    (asserts! (is-eq (get state trade) STATE-CREATED) ERR-INVALID-STATE)
    (asserts! (or (is-eq caller (get initiator trade)) (is-eq caller (get counterparty trade))) ERR-UNAUTHORIZED)
    (asserts! (>= (stx-get-balance caller) deposit-amount) ERR-INSUFFICIENT-FUNDS)
    
    ;; Transfer STX to contract
    (try! (stx-transfer? deposit-amount caller (as-contract tx-sender)))
    
    ;; Update participant deposit
    (map-set trade-participants { trade-id: trade-id, participant: caller }
      (merge (unwrap-panic (map-get? trade-participants { trade-id: trade-id, participant: caller }))
             { deposit-amount: deposit-amount, confirmed: true }))
    
    ;; Update trade funds
    (let (
      (funds (unwrap-panic (map-get? trade-funds trade-id)))
      (new-funds (if (is-eq caller (get initiator trade))
                   (merge funds { initiator-deposited: deposit-amount, total-held: (+ (get total-held funds) deposit-amount) })
                   (merge funds { counterparty-deposited: deposit-amount, total-held: (+ (get total-held funds) deposit-amount) })))
    )
      (map-set trade-funds trade-id new-funds)
    )
    
    ;; Check if both parties have funded
    (let (
      (initiator-funded (> (get initiator-deposited (unwrap-panic (map-get? trade-funds trade-id))) u0))
      (counterparty-funded (> (get counterparty-deposited (unwrap-panic (map-get? trade-funds trade-id))) u0))
    )
      (if (and initiator-funded counterparty-funded)
        (begin
          (map-set trades trade-id (merge trade { state: STATE-FUNDED, funded-at: current-block }))
          (add-trade-message trade-id "Trade fully funded" true)
        )
        (add-trade-message trade-id "Partial funding received" true)
      )
    )
    
    (ok true)
  )
)

;; Confirm trade execution
(define-public (confirm-trade (trade-id uint))
  (let (
    (trade (unwrap! (map-get? trades trade-id) ERR-TRADE-NOT-FOUND))
    (caller tx-sender)
    (current-block u1000)
  )
    (asserts! (< current-block (get expiry-block trade)) ERR-TRADE-EXPIRED)
    (asserts! (is-eq (get state trade) STATE-FUNDED) ERR-INVALID-STATE)
    (asserts! (or (is-eq caller (get initiator trade)) (is-eq caller (get counterparty trade))) ERR-UNAUTHORIZED)
    
    ;; Update confirmation status
    (let (
      (updated-trade (if (is-eq caller (get initiator trade))
                       (merge trade { initiator-confirmed: true })
                       (merge trade { counterparty-confirmed: true })))
    )
      (map-set trades trade-id updated-trade)
      
      ;; Check if both parties confirmed
      (if (and (get initiator-confirmed updated-trade) (get counterparty-confirmed updated-trade))
        (begin
          (try! (execute-trade trade-id))
          (ok true)
        )
        (begin
          (add-trade-message trade-id "Trade confirmation received" true)
          (ok true)
        )
      )
    )
  )
)

;; Cancel trade (before funding or by mutual agreement)
(define-public (cancel-trade (trade-id uint))
  (let (
    (trade (unwrap! (map-get? trades trade-id) ERR-TRADE-NOT-FOUND))
    (caller tx-sender)
    (funds (unwrap! (map-get? trade-funds trade-id) ERR-TRADE-NOT-FOUND))
  )
    (asserts! (or (is-eq (get state trade) STATE-CREATED) (is-eq (get state trade) STATE-FUNDED)) ERR-INVALID-STATE)
    (asserts! (or (is-eq caller (get initiator trade)) (is-eq caller (get counterparty trade)) (is-eq caller CONTRACT-OWNER)) ERR-UNAUTHORIZED)
    
    ;; Refund any deposited funds
    (if (> (get total-held funds) u0)
      (begin
        (if (> (get initiator-deposited funds) u0)
          (try! (as-contract (stx-transfer? (get initiator-deposited funds) tx-sender (get initiator trade))))
          true
        )
        (if (> (get counterparty-deposited funds) u0)
          (try! (as-contract (stx-transfer? (get counterparty-deposited funds) tx-sender (get counterparty trade))))
          true
        )
      )
      true
    )
    
    ;; Update trade state
    (map-set trades trade-id (merge trade { state: STATE-CANCELLED, completed-at: u1000 }))
    (add-trade-message trade-id "Trade cancelled" true)
    
    (ok true)
  )
)

;; Initiate dispute
(define-public (dispute-trade (trade-id uint) (reason (string-ascii 500)))
  (let (
    (trade (unwrap! (map-get? trades trade-id) ERR-TRADE-NOT-FOUND))
    (caller tx-sender)
    (current-block u1000)
  )
    (asserts! (or (is-eq caller (get initiator trade)) (is-eq caller (get counterparty trade))) ERR-UNAUTHORIZED)
    (asserts! (or (is-eq (get state trade) STATE-FUNDED) (is-eq (get state trade) STATE-ACTIVE)) ERR-INVALID-STATE)
    (asserts! (< current-block (+ (get expiry-block trade) DISPUTE-WINDOW)) ERR-TRADE-EXPIRED)
    
    ;; Create dispute record
    (map-set trade-disputes trade-id {
      disputed-by: caller,
      dispute-reason: reason,
      dispute-timestamp: current-block,
      resolution: "",
      resolved-at: u0,
      resolver: (var-get dispute-resolver),
      resolution-in-favor: (var-get dispute-resolver)
    })
    
    ;; Update trade state
    (map-set trades trade-id (merge trade { state: STATE-DISPUTED }))
    (add-trade-message trade-id "Dispute initiated" true)
    
    (ok true)
  )
)

;; read only functions

;; Get trade details
(define-read-only (get-trade (trade-id uint))
  (map-get? trades trade-id)
)

;; Get trade funds information
(define-read-only (get-trade-funds (trade-id uint))
  (map-get? trade-funds trade-id)
)

;; Get participant information
(define-read-only (get-participant-info (trade-id uint) (participant principal))
  (map-get? trade-participants { trade-id: trade-id, participant: participant })
)

;; Get user statistics
(define-read-only (get-user-stats (user principal))
  (map-get? user-trade-stats user)
)

;; Get platform statistics
(define-read-only (get-platform-stats)
  (ok {
    total-trades: (var-get total-trades),
    total-volume: (var-get total-volume),
    fees-collected: (var-get platform-fees-collected),
    next-trade-id: (var-get next-trade-id)
  })
)

;; Check if trade is ready for execution
(define-read-only (is-trade-ready (trade-id uint))
  (match (map-get? trades trade-id)
    trade (and 
            (is-eq (get state trade) STATE-FUNDED)
            (get initiator-confirmed trade)
            (get counterparty-confirmed trade)
          )
    false
  )
)

;; private functions

;; Execute trade and distribute funds
(define-private (execute-trade (trade-id uint))
  (let (
    (trade (unwrap-panic (map-get? trades trade-id)))
    (funds (unwrap-panic (map-get? trade-funds trade-id)))
    (platform-fee (get platform-fee funds))
    (initiator-gets (- (get counterparty-deposited funds) platform-fee))
    (counterparty-gets (get initiator-deposited funds))
    (current-block u1000)
  )
    ;; Transfer funds to participants
    (try! (as-contract (stx-transfer? initiator-gets tx-sender (get initiator trade))))
    (try! (as-contract (stx-transfer? counterparty-gets tx-sender (get counterparty trade))))
    
    ;; Collect platform fee
    (var-set platform-fees-collected (+ (var-get platform-fees-collected) platform-fee))
    
    ;; Update trade state
    (map-set trades trade-id (merge trade { 
      state: STATE-COMPLETED, 
      completed-at: current-block 
    }))
    
    ;; Update statistics
    (var-set total-volume (+ (var-get total-volume) (get amount trade)))
    (update-user-stats (get initiator trade) trade true)
    (update-user-stats (get counterparty trade) trade true)
    
    (add-trade-message trade-id "Trade completed successfully" true)
    (ok true)
  )
)

;; Add message to trade
(define-private (add-trade-message (trade-id uint) (message (string-ascii 500)) (is-system bool))
  (let (
    (message-id (get-next-message-id trade-id))
  )
    (map-set trade-messages { trade-id: trade-id, message-id: message-id } {
      sender: tx-sender,
      message: message,
      timestamp: u1000,
      is-system: is-system
    })
  )
)

;; Calculate platform fee
(define-private (calculate-platform-fee (amount uint))
  (/ (* amount PLATFORM-FEE-BASIS-POINTS) u10000)
)

;; Update user trading statistics
(define-private (update-user-stats (user principal) (trade (tuple (trade-id uint) (initiator principal) (counterparty principal) (amount uint) (collateral-amount uint) (expiry-block uint) (state uint) (created-at uint) (funded-at uint) (completed-at uint) (trade-terms (string-ascii 500)) (initiator-confirmed bool) (counterparty-confirmed bool))) (completed bool))
  (let (
    (current-stats (default-to { total-trades: u0, completed-trades: u0, cancelled-trades: u0, disputed-trades: u0, total-volume: u0, average-trade-size: u0 }
                               (map-get? user-trade-stats user)))
    (new-total-trades (+ (get total-trades current-stats) u1))
    (new-completed (+ (get completed-trades current-stats) (if completed u1 u0)))
    (new-volume (+ (get total-volume current-stats) (get amount trade)))
    (new-average (/ new-volume new-total-trades))
  )
    (map-set user-trade-stats user {
      total-trades: new-total-trades,
      completed-trades: new-completed,
      cancelled-trades: (get cancelled-trades current-stats),
      disputed-trades: (get disputed-trades current-stats),
      total-volume: new-volume,
      average-trade-size: new-average
    })
  )
)

;; Get next message ID for trade
(define-private (get-next-message-id (trade-id uint))
  ;; This is a simplified implementation
  ;; In a real implementation, you'd want to track message counts per trade
  (+ trade-id u1)
)
