;; Data Tokenization and Licensing Contract
;; Converts personal data into tradeable tokens with granular permission controls

;; Constants
(define-constant contract-owner tx-sender)
(define-constant err-owner-only (err u100))
(define-constant err-not-found (err u101))
(define-constant err-unauthorized (err u102))
(define-constant err-expired (err u103))
(define-constant err-invalid-price (err u104))
(define-constant err-insufficient-payment (err u105))
(define-constant err-already-exists (err u106))
(define-constant err-invalid-duration (err u107))

;; Data categories
(define-constant category-shopping u1)
(define-constant category-location u2)
(define-constant category-health u3)
(define-constant category-browsing u4)
(define-constant category-social u5)

;; Data Variables
(define-data-var next-data-token-id uint u0)
(define-data-var next-license-id uint u0)
(define-data-var platform-fee-percentage uint u5) ;; 5% platform fee

;; Data Maps

;; Store data token information
(define-map data-tokens
  uint
  {
    owner: principal,
    category: uint,
    price-per-day: uint,
    quality-score: uint,
    is-active: bool,
    metadata-hash: (string-ascii 64)
  }
)

;; Store license information
(define-map licenses
  uint
  {
    data-token-id: uint,
    licensee: principal,
    start-block: uint,
    end-block: uint,
    price-paid: uint,
    access-count: uint,
    is-revoked: bool
  }
)

;; Track user's data tokens
(define-map user-tokens
  principal
  (list 100 uint)
)

;; Track user's licenses (as buyer)
(define-map user-licenses
  principal
  (list 100 uint)
)

;; Track earnings per user
(define-map user-earnings
  principal
  uint
)

;; Track data access events
(define-map access-logs
  { data-token-id: uint, accessor: principal }
  (list 50 uint) ;; List of block heights when accessed
)

;; Public Functions

;; Create a new data token
(define-public (create-data-token (category uint) (price-per-day uint) (quality-score uint) (metadata-hash (string-ascii 64)))
  (let
    (
      (token-id (var-get next-data-token-id))
      (caller tx-sender)
    )
    (asserts! (> price-per-day u0) err-invalid-price)
    (asserts! (<= quality-score u100) err-invalid-price)
    (asserts! (and (>= category u1) (<= category u5)) err-not-found)
    
    ;; Create the data token
    (map-set data-tokens token-id {
      owner: caller,
      category: category,
      price-per-day: price-per-day,
      quality-score: quality-score,
      is-active: true,
      metadata-hash: metadata-hash
    })
    
    ;; Add to user's token list
    (map-set user-tokens caller 
      (unwrap-panic (as-max-len? (append (default-to (list) (map-get? user-tokens caller)) token-id) u100))
    )
    
    ;; Increment token ID
    (var-set next-data-token-id (+ token-id u1))
    
    (ok token-id)
  )
)

;; Purchase a license for a data token
(define-public (purchase-license (data-token-id uint) (duration-days uint))
  (let
    (
      (data-token (unwrap! (map-get? data-tokens data-token-id) err-not-found))
      (price-per-day (get price-per-day data-token))
      (total-price (* price-per-day duration-days))
      (platform-fee (/ (* total-price (var-get platform-fee-percentage)) u100))
      (owner-payment (- total-price platform-fee))
      (license-id (var-get next-license-id))
      (caller tx-sender)
      (duration-blocks (* duration-days u144)) ;; Approximate blocks per day
    )
    (asserts! (get is-active data-token) err-not-found)
    (asserts! (> duration-days u0) err-invalid-duration)
    (asserts! (<= duration-days u365) err-invalid-duration)
    
    ;; Transfer payment to token owner
    (try! (stx-transfer? owner-payment caller (get owner data-token)))
    
    ;; Transfer platform fee to contract owner
    (try! (stx-transfer? platform-fee caller contract-owner))
    
    ;; Create license
    (map-set licenses license-id {
      data-token-id: data-token-id,
      licensee: caller,
      start-block: stacks-block-height,
      end-block: (+ stacks-block-height duration-blocks),
      price-paid: total-price,
      access-count: u0,
      is-revoked: false
    })
    
    ;; Update user's licenses
    (map-set user-licenses caller
      (unwrap-panic (as-max-len? (append (default-to (list) (map-get? user-licenses caller)) license-id) u100))
    )
    
    ;; Update earnings
    (map-set user-earnings (get owner data-token)
      (+ (default-to u0 (map-get? user-earnings (get owner data-token))) owner-payment)
    )
    
    ;; Increment license ID
    (var-set next-license-id (+ license-id u1))
    
    (ok license-id)
  )
)

;; Record data access
(define-public (record-access (data-token-id uint) (license-id uint))
  (let
    (
      (license (unwrap! (map-get? licenses license-id) err-not-found))
      (caller tx-sender)
      (access-key { data-token-id: data-token-id, accessor: caller })
    )
    (asserts! (is-eq (get licensee license) caller) err-unauthorized)
    (asserts! (is-eq (get data-token-id license) data-token-id) err-unauthorized)
    (asserts! (not (get is-revoked license)) err-unauthorized)
    (asserts! (<= stacks-block-height (get end-block license)) err-expired)
    
    ;; Update access count
    (map-set licenses license-id
      (merge license { access-count: (+ (get access-count license) u1) })
    )
    
    ;; Log access
    (map-set access-logs access-key
      (unwrap-panic (as-max-len? 
        (append (default-to (list) (map-get? access-logs access-key)) stacks-block-height) 
        u50
      ))
    )
    
    (ok true)
  )
)

;; Revoke a license (by data owner)
(define-public (revoke-license (license-id uint))
  (let
    (
      (license (unwrap! (map-get? licenses license-id) err-not-found))
      (data-token (unwrap! (map-get? data-tokens (get data-token-id license)) err-not-found))
      (caller tx-sender)
    )
    (asserts! (is-eq (get owner data-token) caller) err-unauthorized)
    
    ;; Mark license as revoked
    (map-set licenses license-id
      (merge license { is-revoked: true })
    )
    
    (ok true)
  )
)

;; Update data token price
(define-public (update-token-price (token-id uint) (new-price uint))
  (let
    (
      (data-token (unwrap! (map-get? data-tokens token-id) err-not-found))
      (caller tx-sender)
    )
    (asserts! (is-eq (get owner data-token) caller) err-unauthorized)
    (asserts! (> new-price u0) err-invalid-price)
    
    (map-set data-tokens token-id
      (merge data-token { price-per-day: new-price })
    )
    
    (ok true)
  )
)

;; Deactivate data token
(define-public (deactivate-token (token-id uint))
  (let
    (
      (data-token (unwrap! (map-get? data-tokens token-id) err-not-found))
      (caller tx-sender)
    )
    (asserts! (is-eq (get owner data-token) caller) err-unauthorized)
    
    (map-set data-tokens token-id
      (merge data-token { is-active: false })
    )
    
    (ok true)
  )
)

;; Reactivate data token
(define-public (reactivate-token (token-id uint))
  (let
    (
      (data-token (unwrap! (map-get? data-tokens token-id) err-not-found))
      (caller tx-sender)
    )
    (asserts! (is-eq (get owner data-token) caller) err-unauthorized)
    
    (map-set data-tokens token-id
      (merge data-token { is-active: true })
    )
    
    (ok true)
  )
)

;; Read-only functions

;; Get data token info
(define-read-only (get-data-token (token-id uint))
  (map-get? data-tokens token-id)
)

;; Get license info
(define-read-only (get-license (license-id uint))
  (map-get? licenses license-id)
)

;; Get user tokens
(define-read-only (get-user-tokens (user principal))
  (default-to (list) (map-get? user-tokens user))
)

;; Get user licenses
(define-read-only (get-user-licenses (user principal))
  (default-to (list) (map-get? user-licenses user))
)

;; Get user earnings
(define-read-only (get-user-earnings (user principal))
  (default-to u0 (map-get? user-earnings user))
)

;; Check if license is valid
(define-read-only (is-license-valid (license-id uint))
  (match (map-get? licenses license-id)
    license
      (and 
        (not (get is-revoked license))
        (<= stacks-block-height (get end-block license))
      )
    false
  )
)

;; Get access logs
(define-read-only (get-access-logs (data-token-id uint) (accessor principal))
  (default-to (list) (map-get? access-logs { data-token-id: data-token-id, accessor: accessor }))
)

;; Get platform fee percentage
(define-read-only (get-platform-fee)
  (var-get platform-fee-percentage)
)


;; title: data-tokenization-and-licensing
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

