;; Discount Card Processor Contract
;; Process discount cards, calculate patient savings, coordinate reimbursement, track program usage, and improve medication affordability

;; Constants
(define-constant contract-owner tx-sender)
(define-constant err-owner-only (err u100))
(define-constant err-not-found (err u101))
(define-constant err-unauthorized (err u102))
(define-constant err-already-exists (err u103))
(define-constant err-invalid-status (err u104))
(define-constant err-card-inactive (err u105))
(define-constant err-card-expired (err u106))
(define-constant err-invalid-amount (err u107))
(define-constant err-claim-already-processed (err u108))

;; Data Variables
(define-data-var card-id-nonce uint u0)
(define-data-var claim-id-nonce uint u0)
(define-data-var reimbursement-id-nonce uint u0)
(define-data-var total-savings uint u0)

;; Data Maps

;; Discount Cards
(define-map discount-cards
    uint
    {
        card-number: (string-ascii 50),
        holder: principal,
        discount-percentage: uint,
        status: (string-ascii 20),
        activation-date: uint,
        expiration-date: uint,
        usage-count: uint
    }
)

;; Card number to ID mapping
(define-map card-number-to-id
    (string-ascii 50)
    uint
)

;; Prescription Claims
(define-map claims
    uint
    {
        card-id: uint,
        patient: principal,
        pharmacy: principal,
        medication-name: (string-ascii 100),
        original-cost: uint,
        discount-applied: uint,
        final-cost: uint,
        savings-amount: uint,
        claim-date: uint,
        status: (string-ascii 20)
    }
)

;; Reimbursements
(define-map reimbursements
    uint
    {
        claim-id: uint,
        pharmacy: principal,
        reimbursement-amount: uint,
        payment-status: (string-ascii 20),
        requested-date: uint,
        paid-date: (optional uint)
    }
)

;; Authorized pharmacies
(define-map authorized-pharmacies principal bool)

;; Program administrators
(define-map program-administrators principal bool)

;; Pharmacy statistics
(define-map pharmacy-stats
    principal
    {
        claims-processed: uint,
        total-savings-provided: uint,
        pending-reimbursement: uint
    }
)

;; Patient usage tracking
(define-map patient-usage
    principal
    {
        cards-held: uint,
        total-savings: uint,
        claims-count: uint
    }
)

;; Read-only functions

(define-read-only (get-card (card-id uint))
    (map-get? discount-cards card-id)
)

(define-read-only (get-card-by-number (card-number (string-ascii 50)))
    (match (map-get? card-number-to-id card-number)
        card-id (map-get? discount-cards card-id)
        none
    )
)

(define-read-only (get-claim (claim-id uint))
    (map-get? claims claim-id)
)

(define-read-only (get-reimbursement (reimbursement-id uint))
    (map-get? reimbursements reimbursement-id)
)

(define-read-only (is-authorized-pharmacy (pharmacy principal))
    (default-to false (map-get? authorized-pharmacies pharmacy))
)

(define-read-only (is-program-administrator (admin principal))
    (default-to false (map-get? program-administrators admin))
)

(define-read-only (get-pharmacy-stats (pharmacy principal))
    (default-to {claims-processed: u0, total-savings-provided: u0, pending-reimbursement: u0}
        (map-get? pharmacy-stats pharmacy))
)

(define-read-only (get-patient-usage (patient principal))
    (default-to {cards-held: u0, total-savings: u0, claims-count: u0}
        (map-get? patient-usage patient))
)

(define-read-only (get-total-program-savings)
    (var-get total-savings)
)

;; Public functions

;; Authorize pharmacy
(define-public (authorize-pharmacy (pharmacy principal))
    (begin
        (asserts! (is-eq tx-sender contract-owner) err-owner-only)
        (ok (map-set authorized-pharmacies pharmacy true))
    )
)

;; Add program administrator
(define-public (add-administrator (admin principal))
    (begin
        (asserts! (is-eq tx-sender contract-owner) err-owner-only)
        (ok (map-set program-administrators admin true))
    )
)

;; Register discount card
(define-public (register-card 
    (card-number (string-ascii 50))
    (holder principal)
    (discount-percentage uint)
    (expiration-date uint)
)
    (let
        (
            (new-card-id (+ (var-get card-id-nonce) u1))
            (current-patient-usage (get-patient-usage holder))
        )
        (asserts! (is-program-administrator tx-sender) err-unauthorized)
        (asserts! (is-none (map-get? card-number-to-id card-number)) err-already-exists)
        (asserts! (<= discount-percentage u100) err-invalid-amount)
        
        (map-set discount-cards new-card-id
            {
                card-number: card-number,
                holder: holder,
                discount-percentage: discount-percentage,
                status: "active",
                activation-date: block-height,
                expiration-date: expiration-date,
                usage-count: u0
            }
        )
        (map-set card-number-to-id card-number new-card-id)
        (map-set patient-usage holder (merge current-patient-usage 
            {cards-held: (+ (get cards-held current-patient-usage) u1)}))
        (var-set card-id-nonce new-card-id)
        (ok new-card-id)
    )
)

;; Process prescription claim
(define-public (process-claim
    (card-id uint)
    (patient principal)
    (medication-name (string-ascii 100))
    (original-cost uint)
)
    (let
        (
            (card (unwrap! (map-get? discount-cards card-id) err-not-found))
            (new-claim-id (+ (var-get claim-id-nonce) u1))
            (discount-amount (/ (* original-cost (get discount-percentage card)) u100))
            (final-cost (- original-cost discount-amount))
            (current-pharmacy-stats (get-pharmacy-stats tx-sender))
            (current-patient-usage (get-patient-usage patient))
        )
        (asserts! (is-authorized-pharmacy tx-sender) err-unauthorized)
        (asserts! (is-eq (get status card) "active") err-card-inactive)
        (asserts! (> (get expiration-date card) block-height) err-card-expired)
        (asserts! (is-eq (get holder card) patient) err-unauthorized)
        (asserts! (> original-cost u0) err-invalid-amount)
        
        (map-set claims new-claim-id
            {
                card-id: card-id,
                patient: patient,
                pharmacy: tx-sender,
                medication-name: medication-name,
                original-cost: original-cost,
                discount-applied: (get discount-percentage card),
                final-cost: final-cost,
                savings-amount: discount-amount,
                claim-date: block-height,
                status: "processed"
            }
        )
        
        ;; Update card usage
        (map-set discount-cards card-id (merge card {usage-count: (+ (get usage-count card) u1)}))
        
        ;; Update pharmacy stats
        (map-set pharmacy-stats tx-sender
            {
                claims-processed: (+ (get claims-processed current-pharmacy-stats) u1),
                total-savings-provided: (+ (get total-savings-provided current-pharmacy-stats) discount-amount),
                pending-reimbursement: (+ (get pending-reimbursement current-pharmacy-stats) discount-amount)
            }
        )
        
        ;; Update patient usage
        (map-set patient-usage patient
            {
                cards-held: (get cards-held current-patient-usage),
                total-savings: (+ (get total-savings current-patient-usage) discount-amount),
                claims-count: (+ (get claims-count current-patient-usage) u1)
            }
        )
        
        ;; Update total program savings
        (var-set total-savings (+ (var-get total-savings) discount-amount))
        
        (var-set claim-id-nonce new-claim-id)
        (ok new-claim-id)
    )
)

;; Request reimbursement
(define-public (request-reimbursement (claim-id uint))
    (let
        (
            (claim (unwrap! (map-get? claims claim-id) err-not-found))
            (new-reimbursement-id (+ (var-get reimbursement-id-nonce) u1))
        )
        (asserts! (is-eq tx-sender (get pharmacy claim)) err-unauthorized)
        (asserts! (is-eq (get status claim) "processed") err-invalid-status)
        
        (map-set reimbursements new-reimbursement-id
            {
                claim-id: claim-id,
                pharmacy: tx-sender,
                reimbursement-amount: (get savings-amount claim),
                payment-status: "pending",
                requested-date: block-height,
                paid-date: none
            }
        )
        
        (var-set reimbursement-id-nonce new-reimbursement-id)
        (ok new-reimbursement-id)
    )
)

;; Process reimbursement payment
(define-public (process-reimbursement-payment (reimbursement-id uint))
    (let
        (
            (reimbursement (unwrap! (map-get? reimbursements reimbursement-id) err-not-found))
            (current-pharmacy-stats (get-pharmacy-stats (get pharmacy reimbursement)))
        )
        (asserts! (is-program-administrator tx-sender) err-unauthorized)
        (asserts! (is-eq (get payment-status reimbursement) "pending") err-invalid-status)
        
        (map-set reimbursements reimbursement-id (merge reimbursement
            {
                payment-status: "paid",
                paid-date: (some block-height)
            }
        ))
        
        ;; Update pharmacy pending reimbursement
        (map-set pharmacy-stats (get pharmacy reimbursement)
            (merge current-pharmacy-stats
                {pending-reimbursement: (- (get pending-reimbursement current-pharmacy-stats) 
                    (get reimbursement-amount reimbursement))}
            )
        )
        
        (ok true)
    )
)

;; Deactivate card
(define-public (deactivate-card (card-id uint))
    (let
        (
            (card (unwrap! (map-get? discount-cards card-id) err-not-found))
        )
        (asserts! (or (is-program-administrator tx-sender) (is-eq tx-sender (get holder card))) err-unauthorized)
        (map-set discount-cards card-id (merge card {status: "inactive"}))
        (ok true)
    )
)

;; Reactivate card
(define-public (reactivate-card (card-id uint))
    (let
        (
            (card (unwrap! (map-get? discount-cards card-id) err-not-found))
        )
        (asserts! (is-program-administrator tx-sender) err-unauthorized)
        (map-set discount-cards card-id (merge card {status: "active"}))
        (ok true)
    )
)

;; Update card expiration
(define-public (update-card-expiration (card-id uint) (new-expiration-date uint))
    (let
        (
            (card (unwrap! (map-get? discount-cards card-id) err-not-found))
        )
        (asserts! (is-program-administrator tx-sender) err-unauthorized)
        (map-set discount-cards card-id (merge card {expiration-date: new-expiration-date}))
        (ok true)
    )
)
