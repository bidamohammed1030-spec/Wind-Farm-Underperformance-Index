;; Wind Oracle Contract
;; Manages wind speed data from MERRA2/ERA5 hub-height measurements and on-site SCADA
;; Provides tamper-proof wind resource records for production index calculations

;; Constants
(define-constant contract-owner tx-sender)
(define-constant err-owner-only (err u100))
(define-constant err-invalid-data (err u101))
(define-constant err-data-exists (err u102))
(define-constant err-unauthorized-source (err u103))
(define-constant err-stale-data (err u104))
(define-constant err-out-of-range (err u105))

;; Data source types
(define-constant source-merra2 u1)
(define-constant source-era5 u2)
(define-constant source-scada u3)

;; Data validation constants
(define-constant min-wind-speed u0)
(define-constant max-wind-speed u50000) ;; 50 m/s in hundredths
(define-constant max-data-age-blocks u144) ;; ~24 hours

;; Data Variables
(define-data-var oracle-admin principal contract-owner)
(define-data-var data-update-counter uint u0)
(define-data-var consensus-threshold uint u2) ;; Require 2 sources minimum

;; Data Maps
;; Wind speed readings: timestamp -> source -> wind speed (in hundredths of m/s)
(define-map wind-data
  { timestamp: uint, source: uint }
  {
    wind-speed: uint,
    block-height: uint,
    reporter: principal,
    verified: bool
  }
)

;; Authorized data sources
(define-map authorized-sources
  { source: uint }
  { enabled: bool, reporter: principal }
)

;; Daily aggregated wind data for efficient querying
(define-map daily-wind-summary
  { day: uint } ;; Unix day number
  {
    avg-wind-speed: uint,
    max-wind-speed: uint,
    min-wind-speed: uint,
    data-points: uint,
    sources-count: uint
  }
)

;; Site metadata
(define-map site-info
  { site-id: uint }
  {
    latitude: int,
    longitude: int,
    hub-height: uint,
    active: bool
  }
)

;; Read-only functions

(define-read-only (get-wind-data (timestamp uint) (source uint))
  (map-get? wind-data { timestamp: timestamp, source: source })
)

(define-read-only (get-daily-summary (day uint))
  (map-get? daily-wind-summary { day: day })
)

(define-read-only (get-site-info (site-id uint))
  (map-get? site-info { site-id: site-id })
)

(define-read-only (is-source-authorized (source uint))
  (match (map-get? authorized-sources { source: source })
    auth-data (get enabled auth-data)
    false
  )
)

(define-read-only (get-oracle-admin)
  (var-get oracle-admin)
)

(define-read-only (get-consensus-threshold)
  (var-get consensus-threshold)
)

(define-read-only (get-update-counter)
  (var-get data-update-counter)
)

(define-read-only (validate-wind-speed (wind-speed uint))
  (and
    (>= wind-speed min-wind-speed)
    (<= wind-speed max-wind-speed)
  )
)

;; Private functions

(define-private (is-admin (caller principal))
  (is-eq caller (var-get oracle-admin))
)

(define-private (increment-counter)
  (var-set data-update-counter (+ (var-get data-update-counter) u1))
)

(define-private (calculate-day-from-timestamp (timestamp uint))
  (/ timestamp u86400)
)

;; Public functions

(define-public (submit-wind-data (timestamp uint) (source uint) (wind-speed uint))
  (let
    (
      (caller tx-sender)
      (current-height stacks-block-height)
    )
    ;; Validate source is authorized
    (asserts! (is-source-authorized source) err-unauthorized-source)
    
    ;; Validate wind speed is in acceptable range
    (asserts! (validate-wind-speed wind-speed) err-out-of-range)
    
    ;; Check data doesn't already exist
    (asserts! (is-none (get-wind-data timestamp source)) err-data-exists)
    
    ;; Store wind data
    (map-set wind-data
      { timestamp: timestamp, source: source }
      {
        wind-speed: wind-speed,
        block-height: current-height,
        reporter: caller,
        verified: false
      }
    )
    
    ;; Increment counter
    (increment-counter)
    
    (ok true)
  )
)

(define-public (verify-wind-data (timestamp uint) (source uint))
  (let
    (
      (data (unwrap! (get-wind-data timestamp source) err-invalid-data))
    )
    ;; Only admin can verify
    (asserts! (is-admin tx-sender) err-owner-only)
    
    ;; Update verified status
    (map-set wind-data
      { timestamp: timestamp, source: source }
      (merge data { verified: true })
    )
    
    (ok true)
  )
)

(define-public (update-daily-summary (day uint) (avg-speed uint) (max-speed uint) (min-speed uint) (points uint) (sources uint))
  (begin
    ;; Only admin can update summaries
    (asserts! (is-admin tx-sender) err-owner-only)
    
    ;; Validate data
    (asserts! (and (validate-wind-speed avg-speed) (validate-wind-speed max-speed) (validate-wind-speed min-speed)) err-invalid-data)
    
    (map-set daily-wind-summary
      { day: day }
      {
        avg-wind-speed: avg-speed,
        max-wind-speed: max-speed,
        min-wind-speed: min-speed,
        data-points: points,
        sources-count: sources
      }
    )
    
    (ok true)
  )
)

(define-public (register-site (site-id uint) (latitude int) (longitude int) (hub-height uint))
  (begin
    ;; Only admin can register sites
    (asserts! (is-admin tx-sender) err-owner-only)
    
    (map-set site-info
      { site-id: site-id }
      {
        latitude: latitude,
        longitude: longitude,
        hub-height: hub-height,
        active: true
      }
    )
    
    (ok true)
  )
)

(define-public (authorize-source (source uint) (reporter principal))
  (begin
    ;; Only admin can authorize sources
    (asserts! (is-admin tx-sender) err-owner-only)
    
    (map-set authorized-sources
      { source: source }
      { enabled: true, reporter: reporter }
    )
    
    (ok true)
  )
)

(define-public (revoke-source (source uint))
  (begin
    ;; Only admin can revoke sources
    (asserts! (is-admin tx-sender) err-owner-only)
    
    (map-set authorized-sources
      { source: source }
      { enabled: false, reporter: contract-owner }
    )
    
    (ok true)
  )
)

(define-public (set-consensus-threshold (new-threshold uint))
  (begin
    ;; Only admin can set threshold
    (asserts! (is-admin tx-sender) err-owner-only)
    
    ;; Threshold must be between 1 and 3
    (asserts! (and (>= new-threshold u1) (<= new-threshold u3)) err-invalid-data)
    
    (var-set consensus-threshold new-threshold)
    
    (ok true)
  )
)

(define-public (transfer-admin (new-admin principal))
  (begin
    ;; Only current admin can transfer
    (asserts! (is-admin tx-sender) err-owner-only)
    
    (var-set oracle-admin new-admin)
    
    (ok true)
  )
)

;; Initialize default authorized sources
(map-set authorized-sources { source: source-merra2 } { enabled: true, reporter: contract-owner })
(map-set authorized-sources { source: source-era5 } { enabled: true, reporter: contract-owner })
(map-set authorized-sources { source: source-scada } { enabled: true, reporter: contract-owner })

;; title: wind-oracle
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

