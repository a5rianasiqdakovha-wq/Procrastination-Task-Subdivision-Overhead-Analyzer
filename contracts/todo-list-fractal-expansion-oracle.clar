;; Todo List Fractal Expansion Oracle
;; Predicts when a task will recursively spawn infinite checkboxes

;; Constants
(define-constant contract-owner tx-sender)
(define-constant err-owner-only (err u100))
(define-constant err-not-found (err u101))
(define-constant err-already-exists (err u102))
(define-constant err-invalid-depth (err u103))
(define-constant err-invalid-complexity (err u104))
(define-constant err-expansion-overflow (err u105))

;; Thresholds for fractal expansion detection
(define-constant max-safe-depth u10)
(define-constant critical-complexity-score u85)
(define-constant fractal-expansion-threshold u75)

;; Data Variables
(define-data-var task-counter uint u0)
(define-data-var total-tasks-analyzed uint u0)
(define-data-var total-fractal-warnings uint u0)

;; Data Maps
(define-map tasks
  { task-id: uint }
  {
    owner: principal,
    description: (string-ascii 256),
    complexity-score: uint,
    subdivision-depth: uint,
    parent-task-id: (optional uint),
    subtask-count: uint,
    fractal-probability: uint,
    created-at: uint,
    is-fractal: bool
  }
)

(define-map task-subdivision-history
  { task-id: uint, depth-level: uint }
  {
    subtasks-created: uint,
    timestamp: uint
  }
)

(define-map user-task-stats
  { user: principal }
  {
    total-tasks: uint,
    fractal-tasks: uint,
    avg-complexity: uint,
    max-depth-reached: uint
  }
)

;; Private Functions
(define-private (calculate-fractal-probability (complexity uint) (depth uint) (subtask-count uint))
  (let
    (
      (depth-factor (* depth u8))
      (complexity-factor (/ complexity u2))
      (subtask-factor (* subtask-count u3))
      (raw-probability (+ depth-factor (+ complexity-factor subtask-factor)))
    )
    (if (> raw-probability u100)
      u100
      raw-probability
    )
  )
)

(define-private (is-fractal-expansion (probability uint) (depth uint))
  (or
    (>= probability fractal-expansion-threshold)
    (> depth max-safe-depth)
  )
)

(define-private (update-user-stats (user principal) (complexity uint) (depth uint) (is-fractal bool))
  (let
    (
      (current-stats (default-to
        { total-tasks: u0, fractal-tasks: u0, avg-complexity: u0, max-depth-reached: u0 }
        (map-get? user-task-stats { user: user })
      ))
      (new-total (+ (get total-tasks current-stats) u1))
      (new-fractal (if is-fractal (+ (get fractal-tasks current-stats) u1) (get fractal-tasks current-stats)))
      (new-avg (/ (+ (* (get avg-complexity current-stats) (get total-tasks current-stats)) complexity) new-total))
      (new-max-depth (if (> depth (get max-depth-reached current-stats)) depth (get max-depth-reached current-stats)))
    )
    (map-set user-task-stats
      { user: user }
      {
        total-tasks: new-total,
        fractal-tasks: new-fractal,
        avg-complexity: new-avg,
        max-depth-reached: new-max-depth
      }
    )
  )
)

;; Public Functions
(define-public (register-task (description (string-ascii 256)) (complexity-score uint) (parent-id (optional uint)))
  (let
    (
      (task-id (+ (var-get task-counter) u1))
      (depth (match parent-id
        parent-val (+ (get subdivision-depth (unwrap! (map-get? tasks { task-id: parent-val }) err-not-found)) u1)
        u0
      ))
    )
    (asserts! (<= complexity-score u100) err-invalid-complexity)
    (asserts! (<= depth u20) err-invalid-depth)
    
    (let
      (
        (fractal-prob (calculate-fractal-probability complexity-score depth u0))
        (is-fractal-task (is-fractal-expansion fractal-prob depth))
      )
      (map-set tasks
        { task-id: task-id }
        {
          owner: tx-sender,
          description: description,
          complexity-score: complexity-score,
          subdivision-depth: depth,
          parent-task-id: parent-id,
          subtask-count: u0,
          fractal-probability: fractal-prob,
          created-at: burn-block-height,
          is-fractal: is-fractal-task
        }
      )
      
      (map-set task-subdivision-history
        { task-id: task-id, depth-level: depth }
        { subtasks-created: u0, timestamp: burn-block-height }
      )
      
      (update-user-stats tx-sender complexity-score depth is-fractal-task)
      
      (var-set task-counter task-id)
      (var-set total-tasks-analyzed (+ (var-get total-tasks-analyzed) u1))
      
      (if is-fractal-task
        (var-set total-fractal-warnings (+ (var-get total-fractal-warnings) u1))
        true
      )
      
      (ok task-id)
    )
  )
)

(define-public (add-subtask (parent-id uint) (description (string-ascii 256)) (complexity-score uint))
  (let
    (
      (parent-task (unwrap! (map-get? tasks { task-id: parent-id }) err-not-found))
      (new-subtask-count (+ (get subtask-count parent-task) u1))
      (current-depth (get subdivision-depth parent-task))
      (new-depth (+ current-depth u1))
    )
    (asserts! (is-eq (get owner parent-task) tx-sender) err-owner-only)
    (asserts! (<= complexity-score u100) err-invalid-complexity)
    (asserts! (< new-depth u20) err-invalid-depth)
    
    (map-set tasks
      { task-id: parent-id }
      (merge parent-task { subtask-count: new-subtask-count })
    )
    
    (register-task description complexity-score (some parent-id))
  )
)

(define-public (update-task-complexity (task-id uint) (new-complexity uint))
  (let
    (
      (task (unwrap! (map-get? tasks { task-id: task-id }) err-not-found))
    )
    (asserts! (is-eq (get owner task) tx-sender) err-owner-only)
    (asserts! (<= new-complexity u100) err-invalid-complexity)
    
    (let
      (
        (new-fractal-prob (calculate-fractal-probability 
          new-complexity 
          (get subdivision-depth task) 
          (get subtask-count task)
        ))
        (new-is-fractal (is-fractal-expansion new-fractal-prob (get subdivision-depth task)))
      )
      (map-set tasks
        { task-id: task-id }
        (merge task {
          complexity-score: new-complexity,
          fractal-probability: new-fractal-prob,
          is-fractal: new-is-fractal
        })
      )
      (ok true)
    )
  )
)

;; Read-only Functions
(define-read-only (get-task (task-id uint))
  (ok (unwrap! (map-get? tasks { task-id: task-id }) err-not-found))
)

(define-read-only (get-fractal-probability (task-id uint))
  (ok (get fractal-probability (unwrap! (map-get? tasks { task-id: task-id }) err-not-found)))
)

(define-read-only (is-task-fractal (task-id uint))
  (ok (get is-fractal (unwrap! (map-get? tasks { task-id: task-id }) err-not-found)))
)

(define-read-only (get-user-stats (user principal))
  (ok (unwrap! (map-get? user-task-stats { user: user }) err-not-found))
)

(define-read-only (get-task-depth (task-id uint))
  (ok (get subdivision-depth (unwrap! (map-get? tasks { task-id: task-id }) err-not-found)))
)

(define-read-only (get-subtask-count (task-id uint))
  (ok (get subtask-count (unwrap! (map-get? tasks { task-id: task-id }) err-not-found)))
)

(define-read-only (get-global-stats)
  (ok {
    total-tasks: (var-get total-tasks-analyzed),
    total-warnings: (var-get total-fractal-warnings),
    current-task-id: (var-get task-counter)
  })
)

(define-read-only (predict-expansion-risk (complexity uint) (depth uint) (subtasks uint))
  (let
    (
      (probability (calculate-fractal-probability complexity depth subtasks))
    )
    (ok {
      probability: probability,
      is-risky: (is-fractal-expansion probability depth),
      warning-level: (if (>= probability u90) "critical"
                      (if (>= probability u75) "high"
                      (if (>= probability u50) "medium" "low")))
    })
  )
)

;; title: todo-list-fractal-expansion-oracle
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

