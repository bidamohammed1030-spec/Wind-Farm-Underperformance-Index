;; Production Index Contract
;; Converts wind speed data to expected energy yield using power curve ensemble models
;; Calculates performance ratios against climatological baselines

;; Constants
(define-constant contract-owner tx-sender)
(define-constant err-owner-only (err u200))
(define-constant err-invalid-input (err u201))
(define-constant err-not-found (err u202))
(define-constant err-calculation-error (err u203))
(define-constant err-unauthorized (err u204))

;; Power curve constants (simplified model)
(define-constant cut-in-speed u300) ;; 3 m/s in hundredths
(define-constant rated-speed u1200) ;; 12 m/s in hundredths
(define-constant cut-out-speed u2500) ;; 25 m/s in hundredths
(define-constant default-rated-power u250000) ;; 2500 kW in tenths

;; Conversion constants
(define-constant hours-per-month u730) ;; Average hours per month
(define-constant basis-points u10000) ;; For percentage calculations

;; Data Variables
(define-data-var index-admin principal contract-owner)
(define-data-var total-calculations uint u0)
(define-data-var baseline-adjustment-factor uint u10000) ;; 100% in basis points

;; Data Maps

;; Power curve models for different turbine types
(define-map power-curves
  { turbine-id: uint }
  {
    cut-in: uint,
    rated: uint,
    cut-out: uint,
    rated-power: uint,
    efficiency: uint, ;; in basis points
    active: bool
  }
)

;; Monthly production index calculations
(define-map monthly-production
  { month: uint, site-id: uint }
  {
    expected-yield: uint, ;; in kWh
    actual-yield: uint, ;; in kWh
    performance-ratio: uint, ;; in basis points
    avg-wind-speed: uint,
    calculation-timestamp: uint,
    verified: bool
  }
)

;; Climatological baseline data
(define-map climatology-baseline
  { month: uint, site-id: uint }
  {
    baseline-yield: uint, ;; Expected yield based on historical climate
    p50-yield: uint, ;; 50th percentile yield
    p90-yield: uint, ;; 90th percentile yield (conservative)
    years-of-data: uint
  }
)

;; Site turbine configuration
(define-map site-turbines
  { site-id: uint }
  {
    turbine-id: uint,
    turbine-count: uint,
    total-capacity: uint, ;; in kW
    commissioned-date: uint
  }
)

;; Performance tracking
(define-map performance-stats
  { site-id: uint }
  {
    total-months: uint,
    underperformance-months: uint,
    avg-performance-ratio: uint,
    last-update: uint
  }
)

;; Read-only functions

(define-read-only (get-power-curve (turbine-id uint))
  (map-get? power-curves { turbine-id: turbine-id })
)

(define-read-only (get-monthly-production (month uint) (site-id uint))
  (map-get? monthly-production { month: month, site-id: site-id })
)

(define-read-only (get-climatology-baseline (month uint) (site-id uint))
  (map-get? climatology-baseline { month: month, site-id: site-id })
)

(define-read-only (get-site-turbines (site-id uint))
  (map-get? site-turbines { site-id: site-id })
)

(define-read-only (get-performance-stats (site-id uint))
  (map-get? performance-stats { site-id: site-id })
)

(define-read-only (get-index-admin)
  (var-get index-admin)
)

(define-read-only (get-total-calculations)
  (var-get total-calculations)
)

(define-read-only (get-baseline-adjustment)
  (var-get baseline-adjustment-factor)
)

;; Calculate expected power output from wind speed using simplified power curve
(define-read-only (calculate-power-from-wind (wind-speed uint) (turbine-id uint))
  (let
    (
      (curve (unwrap! (get-power-curve turbine-id) (err u0)))
      (cut-in (get cut-in curve))
      (rated (get rated curve))
      (cut-out (get cut-out curve))
      (max-power (get rated-power curve))
      (efficiency (get efficiency curve))
    )
    (if (< wind-speed cut-in)
      (ok u0)
      (if (>= wind-speed cut-out)
        (ok u0)
        (if (>= wind-speed rated)
          (ok (/ (* max-power efficiency) basis-points))
          ;; Linear approximation between cut-in and rated
          (ok (/ (* (/ (* max-power efficiency) basis-points) (- wind-speed cut-in)) (- rated cut-in)))
        )
      )
    )
  )
)

;; Private functions

(define-private (is-admin (caller principal))
  (is-eq caller (var-get index-admin))
)

(define-private (increment-calculations)
  (var-set total-calculations (+ (var-get total-calculations) u1))
)

;; Public functions

(define-public (register-power-curve (turbine-id uint) (cut-in uint) (rated uint) (cut-out uint) (rated-power uint) (efficiency uint))
  (begin
    ;; Only admin can register power curves
    (asserts! (is-admin tx-sender) err-owner-only)
    
    ;; Validate inputs
    (asserts! (and (< cut-in rated) (< rated cut-out)) err-invalid-input)
    (asserts! (<= efficiency basis-points) err-invalid-input)
    
    (map-set power-curves
      { turbine-id: turbine-id }
      {
        cut-in: cut-in,
        rated: rated,
        cut-out: cut-out,
        rated-power: rated-power,
        efficiency: efficiency,
        active: true
      }
    )
    
    (ok true)
  )
)

(define-public (configure-site-turbines (site-id uint) (turbine-id uint) (count uint) (capacity uint) (commissioned uint))
  (begin
    ;; Only admin can configure sites
    (asserts! (is-admin tx-sender) err-owner-only)
    
    ;; Verify turbine exists
    (asserts! (is-some (get-power-curve turbine-id)) err-not-found)
    
    (map-set site-turbines
      { site-id: site-id }
      {
        turbine-id: turbine-id,
        turbine-count: count,
        total-capacity: capacity,
        commissioned-date: commissioned
      }
    )
    
    (ok true)
  )
)

(define-public (set-climatology-baseline (month uint) (site-id uint) (baseline uint) (p50 uint) (p90 uint) (years uint))
  (begin
    ;; Only admin can set baselines
    (asserts! (is-admin tx-sender) err-owner-only)
    
    ;; Validate p90 <= p50 <= baseline
    (asserts! (and (<= p90 p50) (<= p50 baseline)) err-invalid-input)
    
    (map-set climatology-baseline
      { month: month, site-id: site-id }
      {
        baseline-yield: baseline,
        p50-yield: p50,
        p90-yield: p90,
        years-of-data: years
      }
    )
    
    (ok true)
  )
)

(define-public (calculate-monthly-index (month uint) (site-id uint) (avg-wind-speed uint) (actual-yield uint))
  (let
    (
      (site-config (unwrap! (get-site-turbines site-id) err-not-found))
      (turbine-id (get turbine-id site-config))
      (turbine-count (get turbine-count site-config))
      (power-output (unwrap! (calculate-power-from-wind avg-wind-speed turbine-id) err-calculation-error))
      (expected-monthly (/ (* (* power-output turbine-count) hours-per-month) u1000)) ;; Convert to kWh
      (performance-ratio (if (> expected-monthly u0)
                           (/ (* actual-yield basis-points) expected-monthly)
                           u0))
    )
    ;; Only admin can calculate index
    (asserts! (is-admin tx-sender) err-owner-only)
    
    ;; Store monthly production data
    (map-set monthly-production
      { month: month, site-id: site-id }
      {
        expected-yield: expected-monthly,
        actual-yield: actual-yield,
        performance-ratio: performance-ratio,
        avg-wind-speed: avg-wind-speed,
        calculation-timestamp: stacks-block-height,
        verified: true
      }
    )
    
    ;; Update performance stats
    (match (get-performance-stats site-id)
      stats
        (let
          (
            (new-total-months (+ (get total-months stats) u1))
            (new-underperf (if (< performance-ratio (var-get baseline-adjustment-factor))
                             (+ (get underperformance-months stats) u1)
                             (get underperformance-months stats)))
            (new-avg (/ (+ (* (get avg-performance-ratio stats) (get total-months stats)) performance-ratio) new-total-months))
          )
          (map-set performance-stats
            { site-id: site-id }
            {
              total-months: new-total-months,
              underperformance-months: new-underperf,
              avg-performance-ratio: new-avg,
              last-update: stacks-block-height
            }
          )
        )
      ;; Initialize stats if doesn't exist
      (map-set performance-stats
        { site-id: site-id }
        {
          total-months: u1,
          underperformance-months: (if (< performance-ratio (var-get baseline-adjustment-factor)) u1 u0),
          avg-performance-ratio: performance-ratio,
          last-update: stacks-block-height
        }
      )
    )
    
    ;; Increment counter
    (increment-calculations)
    
    (ok performance-ratio)
  )
)

(define-public (update-baseline-adjustment (new-factor uint))
  (begin
    ;; Only admin can update adjustment
    (asserts! (is-admin tx-sender) err-owner-only)
    
    ;; Factor should be reasonable (50% to 150%)
    (asserts! (and (>= new-factor u5000) (<= new-factor u15000)) err-invalid-input)
    
    (var-set baseline-adjustment-factor new-factor)
    
    (ok true)
  )
)

(define-public (transfer-admin (new-admin principal))
  (begin
    ;; Only current admin can transfer
    (asserts! (is-admin tx-sender) err-owner-only)
    
    (var-set index-admin new-admin)
    
    (ok true)
  )
)

;; Initialize default power curve (generic 2.5 MW turbine)
(map-set power-curves
  { turbine-id: u1 }
  {
    cut-in: u300,
    rated: u1200,
    cut-out: u2500,
    rated-power: u250000,
    efficiency: u9500, ;; 95% efficiency
    active: true
  }
)

;; title: production-index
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

