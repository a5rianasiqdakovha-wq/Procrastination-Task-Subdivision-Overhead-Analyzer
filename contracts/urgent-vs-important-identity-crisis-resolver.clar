;; Urgent vs Important Identity Crisis Resolver
;; Reclassifies 'urgent' emails that were actually calendar invites from 2019

;; Constants
(define-constant contract-owner tx-sender)
(define-constant err-owner-only (err u200))
(define-constant err-not-found (err u201))
(define-constant err-already-classified (err u202))
(define-constant err-invalid-priority (err u203))
(define-constant err-invalid-timestamp (err u204))
(define-constant err-invalid-category (err u205))

;; Time constants (blocks as time units)
(define-constant blocks-per-year u52560) ;; Approximately 52560 blocks per year
(define-constant outdated-threshold u157680) ;; ~3 years in blocks
(define-constant stale-threshold u52560) ;; ~1 year in blocks

;; Priority scoring thresholds
(define-constant urgent-threshold u75)
(define-constant important-threshold u60)
(define-constant low-priority-threshold u30)

;; Data Variables
(define-data-var item-counter uint u0)
(define-data-var total-reclassifications uint u0)
(define-data-var total-outdated-items uint u0)

;; Item Types
(define-constant type-email u1)
(define-constant type-calendar-invite u2)
(define-constant type-task u3)
(define-constant type-reminder u4)

;; Data Maps
(define-map items
  { item-id: uint }
  {
    owner: principal,
    item-type: uint,
    title: (string-ascii 256),
    original-priority: uint,
    current-priority: uint,
    created-timestamp: uint,
    last-modified: uint,
    is-urgent: bool,
    is-important: bool,
    is-outdated: bool,
    reclassification-count: uint
  }
)

(define-map classification-history
  { item-id: uint, version: uint }
  {
    priority-score: uint,
    timestamp: uint,
    reclassified-by: principal,
    reason: (string-ascii 128)
  }
)

(define-map user-classification-stats
  { user: principal }
  {
    total-items: uint,
    urgent-items: uint,
    important-items: uint,
    outdated-items: uint,
    reclassifications-made: uint
  }
)

;; Private Functions
(define-private (calculate-time-decay (original-priority uint) (age-in-blocks uint))
  (let
    (
      (decay-factor (if (>= age-in-blocks outdated-threshold)
          u80
          (if (>= age-in-blocks stale-threshold)
            u40
            u10
          )
      ))
      (decayed-priority (if (> original-priority decay-factor)
        (- original-priority decay-factor)
        u0
      ))
    )
    decayed-priority
  )
)

(define-private (is-item-outdated (created-at uint) (current-block uint))
  (let
    (
      (age (- current-block created-at))
    )
    (>= age outdated-threshold)
  )
)

(define-private (calculate-priority-score (item-type uint) (age uint) (base-priority uint))
  (let
    (
      (type-modifier (if (is-eq item-type type-calendar-invite)
        (if (>= age stale-threshold) u50 u0)
        u0
      ))
      (time-adjusted (calculate-time-decay base-priority age))
      (final-score (if (> time-adjusted type-modifier)
        (- time-adjusted type-modifier)
        u0
      ))
    )
    (if (> final-score u100) u100 final-score)
  )
)

(define-private (update-user-classification-stats 
  (user principal) 
  (is-urgent bool) 
  (is-important bool) 
  (is-outdated bool)
  (is-reclassification bool))
  (let
    (
      (current-stats (default-to
        { total-items: u0, urgent-items: u0, important-items: u0, outdated-items: u0, reclassifications-made: u0 }
        (map-get? user-classification-stats { user: user })
      ))
      (new-total (if is-reclassification (get total-items current-stats) (+ (get total-items current-stats) u1)))
      (new-urgent (if is-urgent (+ (get urgent-items current-stats) u1) (get urgent-items current-stats)))
      (new-important (if is-important (+ (get important-items current-stats) u1) (get important-items current-stats)))
      (new-outdated (if is-outdated (+ (get outdated-items current-stats) u1) (get outdated-items current-stats)))
      (new-reclassifications (if is-reclassification (+ (get reclassifications-made current-stats) u1) (get reclassifications-made current-stats)))
    )
    (map-set user-classification-stats
      { user: user }
      {
        total-items: new-total,
        urgent-items: new-urgent,
        important-items: new-important,
        outdated-items: new-outdated,
        reclassifications-made: new-reclassifications
      }
    )
  )
)

;; Public Functions
(define-public (register-item 
  (item-type uint) 
  (title (string-ascii 256)) 
  (priority uint) 
  (created-timestamp uint))
  (let
    (
      (item-id (+ (var-get item-counter) u1))
      (current-block burn-block-height)
      (age (- current-block created-timestamp))
      (adjusted-priority (calculate-priority-score item-type age priority))
      (is-urgent-item (>= adjusted-priority urgent-threshold))
      (is-important-item (>= adjusted-priority important-threshold))
      (is-outdated-item (is-item-outdated created-timestamp current-block))
    )
    (asserts! (<= priority u100) err-invalid-priority)
    (asserts! (<= created-timestamp current-block) err-invalid-timestamp)
    (asserts! (and (>= item-type u1) (<= item-type u4)) err-invalid-category)
    
    (map-set items
      { item-id: item-id }
      {
        owner: tx-sender,
        item-type: item-type,
        title: title,
        original-priority: priority,
        current-priority: adjusted-priority,
        created-timestamp: created-timestamp,
        last-modified: current-block,
        is-urgent: is-urgent-item,
        is-important: is-important-item,
        is-outdated: is-outdated-item,
        reclassification-count: u0
      }
    )
    
    (map-set classification-history
      { item-id: item-id, version: u0 }
      {
        priority-score: adjusted-priority,
        timestamp: current-block,
        reclassified-by: tx-sender,
        reason: "Initial classification"
      }
    )
    
    (update-user-classification-stats tx-sender is-urgent-item is-important-item is-outdated-item false)
    
    (var-set item-counter item-id)
    
    (if is-outdated-item
      (var-set total-outdated-items (+ (var-get total-outdated-items) u1))
      true
    )
    
    (ok item-id)
  )
)

(define-public (reclassify-item (item-id uint) (new-priority uint) (reason (string-ascii 128)))
  (let
    (
      (item (unwrap! (map-get? items { item-id: item-id }) err-not-found))
      (current-block burn-block-height)
      (age (- current-block (get created-timestamp item)))
      (adjusted-priority (calculate-priority-score (get item-type item) age new-priority))
      (new-urgent (>= adjusted-priority urgent-threshold))
      (new-important (>= adjusted-priority important-threshold))
      (new-outdated (is-item-outdated (get created-timestamp item) current-block))
      (new-reclass-count (+ (get reclassification-count item) u1))
    )
    (asserts! (is-eq (get owner item) tx-sender) err-owner-only)
    (asserts! (<= new-priority u100) err-invalid-priority)
    
    (map-set items
      { item-id: item-id }
      (merge item {
        current-priority: adjusted-priority,
        last-modified: current-block,
        is-urgent: new-urgent,
        is-important: new-important,
        is-outdated: new-outdated,
        reclassification-count: new-reclass-count
      })
    )
    
    (map-set classification-history
      { item-id: item-id, version: new-reclass-count }
      {
        priority-score: adjusted-priority,
        timestamp: current-block,
        reclassified-by: tx-sender,
        reason: reason
      }
    )
    
    (update-user-classification-stats tx-sender new-urgent new-important new-outdated true)
    (var-set total-reclassifications (+ (var-get total-reclassifications) u1))
    
    (ok true)
  )
)

(define-public (auto-reclassify-outdated (item-id uint))
  (let
    (
      (item (unwrap! (map-get? items { item-id: item-id }) err-not-found))
      (age (- burn-block-height (get created-timestamp item)))
    )
    (asserts! (is-eq (get owner item) tx-sender) err-owner-only)
    (asserts! (>= age outdated-threshold) err-invalid-timestamp)
    
    (reclassify-item item-id u10 "Auto-reclassified as outdated")
  )
)

;; Read-only Functions
(define-read-only (get-item (item-id uint))
  (ok (unwrap! (map-get? items { item-id: item-id }) err-not-found))
)

(define-read-only (get-classification-history (item-id uint) (version uint))
  (ok (unwrap! (map-get? classification-history { item-id: item-id, version: version }) err-not-found))
)

(define-read-only (get-user-stats (user principal))
  (ok (unwrap! (map-get? user-classification-stats { user: user }) err-not-found))
)

(define-read-only (check-if-urgent (item-id uint))
  (ok (get is-urgent (unwrap! (map-get? items { item-id: item-id }) err-not-found)))
)

(define-read-only (check-if-important (item-id uint))
  (ok (get is-important (unwrap! (map-get? items { item-id: item-id }) err-not-found)))
)

(define-read-only (check-if-outdated (item-id uint))
  (ok (get is-outdated (unwrap! (map-get? items { item-id: item-id }) err-not-found)))
)

(define-read-only (get-current-priority (item-id uint))
  (ok (get current-priority (unwrap! (map-get? items { item-id: item-id }) err-not-found)))
)

(define-read-only (get-global-stats)
  (ok {
    total-items: (var-get item-counter),
    total-reclassifications: (var-get total-reclassifications),
    total-outdated: (var-get total-outdated-items)
  })
)

(define-read-only (analyze-item-urgency (item-type uint) (age uint) (base-priority uint))
  (let
    (
      (calculated-priority (calculate-priority-score item-type age base-priority))
    )
    (ok {
      adjusted-priority: calculated-priority,
      is-urgent: (>= calculated-priority urgent-threshold),
      is-important: (>= calculated-priority important-threshold),
      is-outdated: (>= age outdated-threshold),
      recommendation: (if (>= age outdated-threshold) "Archive or delete"
                      (if (>= calculated-priority urgent-threshold) "Immediate action required"
                      (if (>= calculated-priority important-threshold) "Schedule for review"
                      "Low priority - defer")))
    })
  )
)

;; title: urgent-vs-important-identity-crisis-resolver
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

