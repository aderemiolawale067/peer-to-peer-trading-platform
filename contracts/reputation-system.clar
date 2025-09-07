;; reputation-system
;; A comprehensive reputation management system for peer-to-peer trading platform
;; Tracks user reputation scores, reviews, and trading history

;; constants
(define-constant CONTRACT-OWNER tx-sender)
(define-constant ERR-UNAUTHORIZED (err u100))
(define-constant ERR-USER-NOT-FOUND (err u101))
(define-constant ERR-INVALID-RATING (err u102))
(define-constant ERR-SELF-RATING (err u103))
(define-constant ERR-ALREADY-RATED (err u104))
(define-constant ERR-INVALID-AMOUNT (err u105))
(define-constant ERR-INSUFFICIENT-REPUTATION (err u106))

(define-constant MIN-RATING u1)
(define-constant MAX-RATING u5)
(define-constant INITIAL-REPUTATION u100)
(define-constant MIN-TRADE-AMOUNT u1000000) ;; 1 STX in microSTX

;; data vars
(define-data-var total-users uint u0)
(define-data-var platform-fee uint u25) ;; 0.25% in basis points

;; data maps
(define-map user-profiles
  principal
  {
    reputation-score: uint,
    total-trades: uint,
    successful-trades: uint,
    total-volume: uint,
    registration-date: uint,
    is-active: bool,
    trust-level: uint
  }
)

(define-map user-ratings
  { rater: principal, ratee: principal }
  {
    rating: uint,
    comment: (string-ascii 280),
    trade-amount: uint,
    timestamp: uint
  }
)

(define-map user-rating-summary
  principal
  {
    total-ratings: uint,
    average-rating: uint,
    five-star: uint,
    four-star: uint,
    three-star: uint,
    two-star: uint,
    one-star: uint
  }
)

(define-map trade-disputes
  uint
  {
    initiator: principal,
    respondent: principal,
    trade-amount: uint,
    dispute-reason: (string-ascii 500),
    status: (string-ascii 20),
    resolution: (string-ascii 500),
    timestamp: uint
  }
)

(define-map user-blacklist
  principal
  { is-blacklisted: bool, reason: (string-ascii 200) }
)

;; public functions

;; Register a new user to the reputation system
(define-public (register-user)
  (let (
    (caller tx-sender)
    (current-block u1000)
  )
    (asserts! (is-none (map-get? user-profiles caller)) ERR-UNAUTHORIZED)
    (map-set user-profiles caller {
      reputation-score: INITIAL-REPUTATION,
      total-trades: u0,
      successful-trades: u0,
      total-volume: u0,
      registration-date: current-block,
      is-active: true,
      trust-level: u1
    })
    (map-set user-rating-summary caller {
      total-ratings: u0,
      average-rating: u0,
      five-star: u0,
      four-star: u0,
      three-star: u0,
      two-star: u0,
      one-star: u0
    })
    (var-set total-users (+ (var-get total-users) u1))
    (ok true)
  )
)

;; Submit a rating for another user
(define-public (rate-user (ratee principal) (rating uint) (comment (string-ascii 280)) (trade-amount uint))
  (let (
    (caller tx-sender)
    (current-block u1000)
    (existing-rating (map-get? user-ratings { rater: caller, ratee: ratee }))
  )
    (asserts! (not (is-eq caller ratee)) ERR-SELF-RATING)
    (asserts! (and (>= rating MIN-RATING) (<= rating MAX-RATING)) ERR-INVALID-RATING)
    (asserts! (>= trade-amount MIN-TRADE-AMOUNT) ERR-INVALID-AMOUNT)
    (asserts! (is-none existing-rating) ERR-ALREADY-RATED)
    (asserts! (is-some (map-get? user-profiles ratee)) ERR-USER-NOT-FOUND)
    (asserts! (is-some (map-get? user-profiles caller)) ERR-USER-NOT-FOUND)
    
    ;; Store the rating
    (map-set user-ratings { rater: caller, ratee: ratee } {
      rating: rating,
      comment: comment,
      trade-amount: trade-amount,
      timestamp: current-block
    })
    
    ;; Update rating summary
    (update-rating-summary ratee rating)
    
    ;; Update reputation score
    (update-reputation-score ratee)
    
    (ok true)
  )
)

;; Update trade statistics
(define-public (update-trade-stats (trader principal) (trade-amount uint) (successful bool))
  (let (
    (profile (unwrap! (map-get? user-profiles trader) ERR-USER-NOT-FOUND))
    (new-total-trades (+ (get total-trades profile) u1))
    (new-successful-trades (if successful (+ (get successful-trades profile) u1) (get successful-trades profile)))
    (new-total-volume (+ (get total-volume profile) trade-amount))
    (new-trust-level (calculate-trust-level new-total-trades new-successful-trades (get reputation-score profile)))
  )
    (map-set user-profiles trader (merge profile {
      total-trades: new-total-trades,
      successful-trades: new-successful-trades,
      total-volume: new-total-volume,
      trust-level: new-trust-level
    }))
    (ok true)
  )
)

;; Blacklist a user (admin only)
(define-public (blacklist-user (user principal) (reason (string-ascii 200)))
  (begin
    (asserts! (is-eq tx-sender CONTRACT-OWNER) ERR-UNAUTHORIZED)
    (map-set user-blacklist user { is-blacklisted: true, reason: reason })
    (ok true)
  )
)

;; Remove user from blacklist (admin only)
(define-public (remove-blacklist (user principal))
  (begin
    (asserts! (is-eq tx-sender CONTRACT-OWNER) ERR-UNAUTHORIZED)
    (map-delete user-blacklist user)
    (ok true)
  )
)

;; File a dispute
(define-public (file-dispute (trade-id uint) (respondent principal) (trade-amount uint) (reason (string-ascii 500)))
  (let (
    (caller tx-sender)
    (current-block u1000)
  )
    (asserts! (is-some (map-get? user-profiles caller)) ERR-USER-NOT-FOUND)
    (asserts! (is-some (map-get? user-profiles respondent)) ERR-USER-NOT-FOUND)
    (asserts! (>= trade-amount MIN-TRADE-AMOUNT) ERR-INVALID-AMOUNT)
    
    (map-set trade-disputes trade-id {
      initiator: caller,
      respondent: respondent,
      trade-amount: trade-amount,
      dispute-reason: reason,
      status: "pending",
      resolution: "",
      timestamp: current-block
    })
    (ok true)
  )
)

;; read only functions

;; Get user profile
(define-read-only (get-user-profile (user principal))
  (map-get? user-profiles user)
)

;; Get user rating summary
(define-read-only (get-rating-summary (user principal))
  (map-get? user-rating-summary user)
)

;; Get specific rating between two users
(define-read-only (get-user-rating (rater principal) (ratee principal))
  (map-get? user-ratings { rater: rater, ratee: ratee })
)

;; Check if user is blacklisted
(define-read-only (is-blacklisted (user principal))
  (default-to false (get is-blacklisted (map-get? user-blacklist user)))
)

;; Get platform statistics
(define-read-only (get-platform-stats)
  (ok {
    total-users: (var-get total-users),
    platform-fee: (var-get platform-fee)
  })
)

;; Calculate trust level based on reputation
(define-read-only (calculate-trust-level (total-trades uint) (successful-trades uint) (reputation-score uint))
  (let (
    (success-rate (if (> total-trades u0) (/ (* successful-trades u100) total-trades) u0))
  )
    (if (and (>= reputation-score u150) (>= success-rate u90) (>= total-trades u10))
      u5  ;; Excellent
      (if (and (>= reputation-score u120) (>= success-rate u80) (>= total-trades u5))
        u4  ;; Good
        (if (and (>= reputation-score u100) (>= success-rate u70) (>= total-trades u3))
          u3  ;; Average
          (if (>= reputation-score u80)
            u2  ;; Below Average
            u1  ;; Poor
          )
        )
      )
    )
  )
)

;; private functions

;; Update rating summary statistics
(define-private (update-rating-summary (user principal) (rating uint))
  (let (
    (current-summary (default-to { total-ratings: u0, average-rating: u0, five-star: u0, four-star: u0, three-star: u0, two-star: u0, one-star: u0 }
                                 (map-get? user-rating-summary user)))
    (new-total (+ (get total-ratings current-summary) u1))
  )
    (map-set user-rating-summary user {
      total-ratings: new-total,
      average-rating: (calculate-new-average current-summary rating),
      five-star: (+ (get five-star current-summary) (if (is-eq rating u5) u1 u0)),
      four-star: (+ (get four-star current-summary) (if (is-eq rating u4) u1 u0)),
      three-star: (+ (get three-star current-summary) (if (is-eq rating u3) u1 u0)),
      two-star: (+ (get two-star current-summary) (if (is-eq rating u2) u1 u0)),
      one-star: (+ (get one-star current-summary) (if (is-eq rating u1) u1 u0))
    })
  )
)

;; Calculate new average rating
(define-private (calculate-new-average (current-summary (tuple (total-ratings uint) (average-rating uint) (five-star uint) (four-star uint) (three-star uint) (two-star uint) (one-star uint))) (new-rating uint))
  (let (
    (current-total (get total-ratings current-summary))
    (current-avg (get average-rating current-summary))
    (total-score (+ (* current-avg current-total) new-rating))
    (new-total (+ current-total u1))
  )
    (/ total-score new-total)
  )
)

;; Update user reputation score based on ratings
(define-private (update-reputation-score (user principal))
  (let (
    (profile (unwrap-panic (map-get? user-profiles user)))
    (rating-summary (unwrap-panic (map-get? user-rating-summary user)))
    (avg-rating (get average-rating rating-summary))
    (total-ratings (get total-ratings rating-summary))
    (base-score (get reputation-score profile))
    (rating-impact (calculate-rating-impact avg-rating total-ratings))
    (new-score (+ base-score rating-impact))
  )
    (map-set user-profiles user (merge profile {
      reputation-score: new-score
    }))
  )
)

;; Calculate the impact of ratings on reputation
(define-private (calculate-rating-impact (avg-rating uint) (total-ratings uint))
  (let (
    (rating-multiplier (if (>= avg-rating u4) u10 (if (>= avg-rating u3) u5 u0)))
    (volume-bonus (if (>= total-ratings u10) u20 (if (>= total-ratings u5) u10 u5)))
  )
    (if (>= avg-rating u3)
      (+ rating-multiplier volume-bonus)
      (- u0 (+ rating-multiplier volume-bonus))
    )
  )
)
