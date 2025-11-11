;; Hedge Payouts Contract
;; Manages financial settlement when monthly energy production falls below contracted floors
;; Executes automatic payouts and maintains transparent audit trail

;; Constants
(define-constant contract-owner tx-sender)
(define-constant err-owner-only (err u300))
(define-constant err-invalid-policy (err u301))
(define-constant err-policy-exists (err u302))
(define-constant err-policy-not-found (err u303))
(define-constant err-insufficient-funds (err u304))
(define-constant err-already-claimed (err u305))
(define-constant err-no-underperformance (err u306))
(define-constant err-policy-expired (err u307))
(define-constant err-policy-not-active (err u308))

;; Payout calculation constants
(define-constant basis-points u10000) ;; 100% = 10000 basis points
(define-constant max-payout-ratio u15000) ;; Maximum 150% payout
(define-constant min-floor-ratio u5000) ;; Minimum floor is 50% of expected

;; Data Variables
(define-data-var payout-admin principal contract-owner)
(define-data-var total-policies uint u0)
(define-data-var total-payouts-made uint u0)
(define-data-var total-amount-paid uint u0)
(define-data-var contract-balance uint u0)

;; Data Maps

;; Hedge policies
(define-map hedge-policies
  { policy-id: uint }
  {
    policyholder: principal,
    site-id: uint,
    floor-performance: uint, ;; Minimum performance ratio in basis points
    coverage-amount: uint, ;; Maximum payout per month in microSTX
    premium-paid: uint,
    start-month: uint,
    end-month: uint,
    active: bool,
    created-at: uint
  }
)

;; Monthly payout claims
(define-map payout-claims
  { policy-id: uint, month: uint }
  {
    actual-performance: uint,
    shortfall: uint, ;; Basis points below floor
    payout-amount: uint,
    claimed: bool,
    claim-timestamp: uint,
    claim-block: uint
  }
)

;; Policy holder balances (prepaid premiums)
(define-map policy-balances
  { policy-id: uint }
  { available-balance: uint, claimed-amount: uint }
)

;; Aggregate payout statistics per site
(define-map site-payout-stats
  { site-id: uint }
  {
    total-policies: uint,
    active-policies: uint,
    total-claims: uint,
    total-paid: uint,
    last-payout: uint
  }
)

;; Premium pool for funding payouts
(define-map premium-pool
  { pool-id: uint }
  {
    total-premiums: uint,
    total-payouts: uint,
    available-funds: uint,
    policy-count: uint
  }
)

;; Read-only functions

(define-read-only (get-policy (policy-id uint))
  (map-get? hedge-policies { policy-id: policy-id })
)

(define-read-only (get-payout-claim (policy-id uint) (month uint))
  (map-get? payout-claims { policy-id: policy-id, month: month })
)

(define-read-only (get-policy-balance (policy-id uint))
  (map-get? policy-balances { policy-id: policy-id })
)

(define-read-only (get-site-stats (site-id uint))
  (map-get? site-payout-stats { site-id: site-id })
)

(define-read-only (get-premium-pool (pool-id uint))
  (map-get? premium-pool { pool-id: pool-id })
)

(define-read-only (get-payout-admin)
  (var-get payout-admin)
)

(define-read-only (get-total-policies)
  (var-get total-policies)
)

(define-read-only (get-total-payouts)
  (var-get total-payouts-made)
)

(define-read-only (get-total-paid)
  (var-get total-amount-paid)
)

(define-read-only (get-contract-balance)
  (var-get contract-balance)
)

;; Calculate payout amount based on shortfall
(define-read-only (calculate-payout (coverage-amount uint) (floor-performance uint) (actual-performance uint))
  (if (>= actual-performance floor-performance)
    (ok u0)
    (let
      (
        (shortfall (- floor-performance actual-performance))
        (payout-ratio (/ (* shortfall basis-points) floor-performance))
        (capped-ratio (if (> payout-ratio max-payout-ratio) max-payout-ratio payout-ratio))
        (payout (/ (* coverage-amount capped-ratio) basis-points))
      )
      (ok payout)
    )
  )
)

;; Check if policy is valid for claim
(define-read-only (is-policy-claimable (policy-id uint) (month uint))
  (match (get-policy policy-id)
    policy
      (ok (and
        (get active policy)
        (>= month (get start-month policy))
        (<= month (get end-month policy))
      ))
    (err err-policy-not-found)
  )
)

;; Private functions

(define-private (is-admin (caller principal))
  (is-eq caller (var-get payout-admin))
)

(define-private (increment-policy-counter)
  (let
    ((new-count (+ (var-get total-policies) u1)))
    (var-set total-policies new-count)
    new-count
  )
)

(define-private (record-payout (amount uint))
  (begin
    (var-set total-payouts-made (+ (var-get total-payouts-made) u1))
    (var-set total-amount-paid (+ (var-get total-amount-paid) amount))
  )
)

;; Public functions

(define-public (create-policy (policyholder principal) (site-id uint) (floor uint) (coverage uint) (premium uint) (start uint) (end uint))
  (let
    (
      (policy-id (increment-policy-counter))
    )
    ;; Only admin can create policies
    (asserts! (is-admin tx-sender) err-owner-only)
    
    ;; Validate inputs
    (asserts! (>= floor min-floor-ratio) err-invalid-policy)
    (asserts! (<= floor basis-points) err-invalid-policy)
    (asserts! (< start end) err-invalid-policy)
    
    ;; Create policy
    (map-set hedge-policies
      { policy-id: policy-id }
      {
        policyholder: policyholder,
        site-id: site-id,
        floor-performance: floor,
        coverage-amount: coverage,
        premium-paid: premium,
        start-month: start,
        end-month: end,
        active: true,
        created-at: stacks-block-height
      }
    )
    
    ;; Initialize policy balance
    (map-set policy-balances
      { policy-id: policy-id }
      { available-balance: coverage, claimed-amount: u0 }
    )
    
    ;; Update site stats
    (match (get-site-stats site-id)
      stats
        (map-set site-payout-stats
          { site-id: site-id }
          {
            total-policies: (+ (get total-policies stats) u1),
            active-policies: (+ (get active-policies stats) u1),
            total-claims: (get total-claims stats),
            total-paid: (get total-paid stats),
            last-payout: (get last-payout stats)
          }
        )
      (map-set site-payout-stats
        { site-id: site-id }
        {
          total-policies: u1,
          active-policies: u1,
          total-claims: u0,
          total-paid: u0,
          last-payout: u0
        }
      )
    )
    
    (ok policy-id)
  )
)

(define-public (process-claim (policy-id uint) (month uint) (actual-performance uint))
  (let
    (
      (policy (unwrap! (get-policy policy-id) err-policy-not-found))
      (floor (get floor-performance policy))
      (coverage (get coverage-amount policy))
      (site-id (get site-id policy))
      (balance-info (unwrap! (get-policy-balance policy-id) err-policy-not-found))
      (payout-amount (unwrap! (calculate-payout coverage floor actual-performance) err-no-underperformance))
    )
    ;; Only admin can process claims
    (asserts! (is-admin tx-sender) err-owner-only)
    
    ;; Verify policy is active and valid for this month
    (asserts! (get active policy) err-policy-not-active)
    (asserts! (>= month (get start-month policy)) err-policy-expired)
    (asserts! (<= month (get end-month policy)) err-policy-expired)
    
    ;; Check if already claimed
    (asserts! (is-none (get-payout-claim policy-id month)) err-already-claimed)
    
    ;; Check if there's underperformance
    (asserts! (> payout-amount u0) err-no-underperformance)
    
    ;; Check available balance
    (asserts! (>= (get available-balance balance-info) payout-amount) err-insufficient-funds)
    
    ;; Record the claim
    (map-set payout-claims
      { policy-id: policy-id, month: month }
      {
        actual-performance: actual-performance,
        shortfall: (- floor actual-performance),
        payout-amount: payout-amount,
        claimed: true,
        claim-timestamp: stacks-block-height,
        claim-block: stacks-block-height
      }
    )
    
    ;; Update policy balance
    (map-set policy-balances
      { policy-id: policy-id }
      {
        available-balance: (- (get available-balance balance-info) payout-amount),
        claimed-amount: (+ (get claimed-amount balance-info) payout-amount)
      }
    )
    
    ;; Update site stats
    (match (get-site-stats site-id)
      stats
        (map-set site-payout-stats
          { site-id: site-id }
          (merge stats {
            total-claims: (+ (get total-claims stats) u1),
            total-paid: (+ (get total-paid stats) payout-amount),
            last-payout: stacks-block-height
          })
        )
      true
    )
    
    ;; Record global payout
    (record-payout payout-amount)
    
    (ok payout-amount)
  )
)

(define-public (deactivate-policy (policy-id uint))
  (let
    (
      (policy (unwrap! (get-policy policy-id) err-policy-not-found))
      (site-id (get site-id policy))
    )
    ;; Only admin or policyholder can deactivate
    (asserts! (or (is-admin tx-sender) (is-eq tx-sender (get policyholder policy))) err-owner-only)
    
    ;; Update policy
    (map-set hedge-policies
      { policy-id: policy-id }
      (merge policy { active: false })
    )
    
    ;; Update site active count
    (match (get-site-stats site-id)
      stats
        (map-set site-payout-stats
          { site-id: site-id }
          (merge stats { active-policies: (- (get active-policies stats) u1) })
        )
      true
    )
    
    (ok true)
  )
)

(define-public (fund-contract (amount uint))
  (begin
    (var-set contract-balance (+ (var-get contract-balance) amount))
    (ok true)
  )
)

(define-public (update-premium-pool (pool-id uint) (premiums uint) (payouts uint) (available uint) (policy-count uint))
  (begin
    ;; Only admin can update pool
    (asserts! (is-admin tx-sender) err-owner-only)
    
    (map-set premium-pool
      { pool-id: pool-id }
      {
        total-premiums: premiums,
        total-payouts: payouts,
        available-funds: available,
        policy-count: policy-count
      }
    )
    
    (ok true)
  )
)

(define-public (transfer-admin (new-admin principal))
  (begin
    ;; Only current admin can transfer
    (asserts! (is-admin tx-sender) err-owner-only)
    
    (var-set payout-admin new-admin)
    
    (ok true)
  )
)

;; Initialize default premium pool
(map-set premium-pool
  { pool-id: u1 }
  {
    total-premiums: u0,
    total-payouts: u0,
    available-funds: u0,
    policy-count: u0
  }
)

;; title: hedge-payouts
;; version:
;; summary:
;; description:

;; traits
;;

;; token definitions
;;

;; constants
;;

;; data vars
;;

;; data maps
;;

;; public functions
;;

;; read only functions
;;

;; private functions
;;

