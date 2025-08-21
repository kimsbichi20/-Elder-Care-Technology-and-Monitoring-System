;; Medication Management Contract
;; Manages medication schedules, adherence tracking, and reminders

;; Constants
(define-constant CONTRACT-OWNER tx-sender)
(define-constant ERR-NOT-AUTHORIZED (err u300))
(define-constant ERR-MEDICATION-NOT-FOUND (err u301))
(define-constant ERR-INVALID-INPUT (err u302))
(define-constant ERR-PATIENT-NOT-FOUND (err u303))

;; Data Variables
(define-data-var medication-counter uint u0)
(define-data-var dose-counter uint u0)

;; Data Maps
(define-map medications
  { medication-id: uint }
  {
    patient-id: (string-ascii 50),
    medication-name: (string-ascii 100),
    dosage-amount: uint,
    dosage-unit: (string-ascii 10),
    frequency-per-day: uint,
    prescribed-by: principal,
    start-date: uint,
    end-date: (optional uint),
    active: bool
  }
)

(define-map medication-schedule
  { medication-id: uint, time-slot: uint } ;; time-slot: 0=morning, 1=afternoon, 2=evening, 3=night
  {
    scheduled-time: uint, ;; hour of day (0-23)
    enabled: bool
  }
)

(define-map dose-records
  { dose-id: uint }
  {
    medication-id: uint,
    patient-id: (string-ascii 50),
    scheduled-time: uint,
    actual-time: (optional uint),
    taken: bool,
    missed: bool,
    notes: (string-ascii 200)
  }
)

(define-map medication-inventory
  { medication-id: uint }
  {
    current-supply: uint,
    total-doses: uint,
    refill-threshold: uint,
    last-refill: uint
  }
)

(define-map adherence-stats
  { patient-id: (string-ascii 50), medication-id: uint }
  {
    total-scheduled: uint,
    total-taken: uint,
    total-missed: uint,
    adherence-percentage: uint,
    last-updated: uint
  }
)

;; Public Functions

;; Add a new medication prescription
(define-public (add-medication (patient-id (string-ascii 50)) (medication-name (string-ascii 100)) (dosage-amount uint) (dosage-unit (string-ascii 10)) (frequency-per-day uint) (prescribed-by principal))
  (let ((medication-id (+ (var-get medication-counter) u1)))
    (asserts! (> (len patient-id) u0) ERR-INVALID-INPUT)
    (asserts! (> (len medication-name) u0) ERR-INVALID-INPUT)
    (asserts! (> dosage-amount u0) ERR-INVALID-INPUT)
    (asserts! (and (> frequency-per-day u0) (<= frequency-per-day u4)) ERR-INVALID-INPUT)

    (map-set medications
      { medication-id: medication-id }
      {
        patient-id: patient-id,
        medication-name: medication-name,
        dosage-amount: dosage-amount,
        dosage-unit: dosage-unit,
        frequency-per-day: frequency-per-day,
        prescribed-by: prescribed-by,
        start-date: block-height,
        end-date: none,
        active: true
      }
    )

    ;; Initialize inventory
    (map-set medication-inventory
      { medication-id: medication-id }
      {
        current-supply: u30, ;; Default 30 doses
        total-doses: u30,
        refill-threshold: u7,
        last-refill: block-height
      }
    )

    ;; Initialize adherence stats
    (map-set adherence-stats
      { patient-id: patient-id, medication-id: medication-id }
      {
        total-scheduled: u0,
        total-taken: u0,
        total-missed: u0,
        adherence-percentage: u100,
        last-updated: block-height
      }
    )

    (var-set medication-counter medication-id)
    (ok medication-id)
  )
)

;; Set medication schedule times
(define-public (set-medication-schedule (medication-id uint) (time-slot uint) (scheduled-time uint))
  (let ((medication (unwrap! (map-get? medications { medication-id: medication-id }) ERR-MEDICATION-NOT-FOUND)))
    (asserts! (< time-slot u4) ERR-INVALID-INPUT) ;; 0-3 time slots
    (asserts! (< scheduled-time u24) ERR-INVALID-INPUT) ;; 0-23 hours
    (asserts! (or
      (is-eq tx-sender (get prescribed-by medication))
      (is-eq tx-sender CONTRACT-OWNER)
    ) ERR-NOT-AUTHORIZED)

    (map-set medication-schedule
      { medication-id: medication-id, time-slot: time-slot }
      {
        scheduled-time: scheduled-time,
        enabled: true
      }
    )
    (ok true)
  )
)

;; Record medication dose taken
(define-public (record-dose-taken (medication-id uint) (patient-id (string-ascii 50)) (notes (string-ascii 200)))
  (let (
    (medication (unwrap! (map-get? medications { medication-id: medication-id }) ERR-MEDICATION-NOT-FOUND))
    (dose-id (+ (var-get dose-counter) u1))
    (inventory (unwrap! (map-get? medication-inventory { medication-id: medication-id }) ERR-MEDICATION-NOT-FOUND))
  )
    (asserts! (is-eq patient-id (get patient-id medication)) ERR-INVALID-INPUT)
    (asserts! (> (get current-supply inventory) u0) (err u304)) ;; No medication left

    ;; Record the dose
    (map-set dose-records
      { dose-id: dose-id }
      {
        medication-id: medication-id,
        patient-id: patient-id,
        scheduled-time: block-height,
        actual-time: (some block-height),
        taken: true,
        missed: false,
        notes: notes
      }
    )

    ;; Update inventory
    (map-set medication-inventory
      { medication-id: medication-id }
      (merge inventory {
        current-supply: (- (get current-supply inventory) u1)
      })
    )

    ;; Update adherence stats
    (try! (update-adherence-stats patient-id medication-id true))

    (var-set dose-counter dose-id)
    (ok dose-id)
  )
)

;; Record missed dose
(define-public (record-dose-missed (medication-id uint) (patient-id (string-ascii 50)) (scheduled-time uint))
  (let (
    (medication (unwrap! (map-get? medications { medication-id: medication-id }) ERR-MEDICATION-NOT-FOUND))
    (dose-id (+ (var-get dose-counter) u1))
  )
    (asserts! (is-eq patient-id (get patient-id medication)) ERR-INVALID-INPUT)

    (map-set dose-records
      { dose-id: dose-id }
      {
        medication-id: medication-id,
        patient-id: patient-id,
        scheduled-time: scheduled-time,
        actual-time: none,
        taken: false,
        missed: true,
        notes: "Dose missed"
      }
    )

    ;; Update adherence stats
    (try! (update-adherence-stats patient-id medication-id false))

    (var-set dose-counter dose-id)
    (ok dose-id)
  )
)

;; Refill medication inventory
(define-public (refill-medication (medication-id uint) (amount uint))
  (let (
    (medication (unwrap! (map-get? medications { medication-id: medication-id }) ERR-MEDICATION-NOT-FOUND))
    (inventory (unwrap! (map-get? medication-inventory { medication-id: medication-id }) ERR-MEDICATION-NOT-FOUND))
  )
    (asserts! (or
      (is-eq tx-sender (get prescribed-by medication))
      (is-eq tx-sender CONTRACT-OWNER)
    ) ERR-NOT-AUTHORIZED)
    (asserts! (> amount u0) ERR-INVALID-INPUT)

    (map-set medication-inventory
      { medication-id: medication-id }
      (merge inventory {
        current-supply: (+ (get current-supply inventory) amount),
        total-doses: (+ (get total-doses inventory) amount),
        last-refill: block-height
      })
    )
    (ok true)
  )
)

;; Private Functions

;; Update adherence statistics
(define-private (update-adherence-stats (patient-id (string-ascii 50)) (medication-id uint) (taken bool))
  (let ((stats (unwrap! (map-get? adherence-stats { patient-id: patient-id, medication-id: medication-id }) ERR-MEDICATION-NOT-FOUND)))
    (let (
      (new-scheduled (+ (get total-scheduled stats) u1))
      (new-taken (if taken (+ (get total-taken stats) u1) (get total-taken stats)))
      (new-missed (if taken (get total-missed stats) (+ (get total-missed stats) u1)))
    )
      (let ((new-percentage (if (> new-scheduled u0) (/ (* new-taken u100) new-scheduled) u0)))
        (map-set adherence-stats
          { patient-id: patient-id, medication-id: medication-id }
          {
            total-scheduled: new-scheduled,
            total-taken: new-taken,
            total-missed: new-missed,
            adherence-percentage: new-percentage,
            last-updated: block-height
          }
        )
        (ok true)
      )
    )
  )
)

;; Read-only Functions

;; Get medication details
(define-read-only (get-medication (medication-id uint))
  (map-get? medications { medication-id: medication-id })
)

;; Get medication schedule
(define-read-only (get-medication-schedule (medication-id uint) (time-slot uint))
  (map-get? medication-schedule { medication-id: medication-id, time-slot: time-slot })
)

;; Get dose record
(define-read-only (get-dose-record (dose-id uint))
  (map-get? dose-records { dose-id: dose-id })
)

;; Get medication inventory
(define-read-only (get-medication-inventory (medication-id uint))
  (map-get? medication-inventory { medication-id: medication-id })
)

;; Get adherence statistics
(define-read-only (get-adherence-stats (patient-id (string-ascii 50)) (medication-id uint))
  (map-get? adherence-stats { patient-id: patient-id, medication-id: medication-id })
)

;; Check if medication needs refill
(define-read-only (needs-refill (medication-id uint))
  (let ((inventory (map-get? medication-inventory { medication-id: medication-id })))
    (match inventory
      inv-data (<= (get current-supply inv-data) (get refill-threshold inv-data))
      false
    )
  )
)

;; Get medication count
(define-read-only (get-medication-count)
  (var-get medication-counter)
)
