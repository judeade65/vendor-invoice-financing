;; Invoice Factoring System Contract
;; Manages B2B invoice financing with supplier advances, buyer approvals, and payment collection

;; Constants
(define-constant contract-owner tx-sender)
(define-constant err-owner-only (err u100))
(define-constant err-not-found (err u101))
(define-constant err-unauthorized (err u102))
(define-constant err-invalid-status (err u103))
(define-constant err-insufficient-funds (err u104))
(define-constant err-already-exists (err u105))
(define-constant err-invalid-amount (err u106))
(define-constant err-payment-overdue (err u107))

;; Data Variables
(define-data-var next-invoice-id uint u1)
(define-data-var total-invoices-submitted uint u0)
(define-data-var total-funds-advanced uint u0)
(define-data-var total-fees-collected uint u0)
(define-data-var platform-balance uint u0)
(define-data-var default-advance-rate uint u85)
(define-data-var default-factoring-fee uint u3)

;; Invoice records
(define-map invoices
  { invoice-id: uint }
  {
    supplier: principal,
    buyer: principal,
    invoice-amount: uint,
    invoice-hash: (buff 32),
    submission-date: uint,
    due-date: uint,
    status: (string-ascii 20),
    buyer-approved: bool,
    advance-amount: uint,
    factoring-fee: uint,
    payment-received: uint
  }
)

;; Supplier accounts
(define-map suppliers
  { supplier: principal }
  {
    active: bool,
    total-invoices: uint,
    total-advanced: uint,
    registration-date: uint
  }
)

;; Buyer accounts
(define-map buyers
  { buyer: principal }
  {
    active: bool,
    total-invoices: uint,
    total-paid: uint,
    registration-date: uint,
    credit-rating: uint
  }
)

;; Dispute records
(define-map disputes
  { invoice-id: uint }
  {
    initiator: principal,
    reason: (string-ascii 256),
    submission-date: uint,
    resolved: bool,
    resolution-date: (optional uint)
  }
)

;; Payment transactions
(define-map payments
  { invoice-id: uint, payment-seq: uint }
  {
    payer: principal,
    amount: uint,
    payment-date: uint,
    payment-type: (string-ascii 20)
  }
)

(define-data-var next-payment-seq uint u1)

;; Read-only functions

(define-read-only (get-invoice (invoice-id uint))
  (ok (map-get? invoices { invoice-id: invoice-id }))
)

(define-read-only (get-supplier-info (supplier principal))
  (ok (map-get? suppliers { supplier: supplier }))
)

(define-read-only (get-buyer-info (buyer principal))
  (ok (map-get? buyers { buyer: buyer }))
)

(define-read-only (get-dispute (invoice-id uint))
  (ok (map-get? disputes { invoice-id: invoice-id }))
)

(define-read-only (get-payment (invoice-id uint) (payment-seq uint))
  (ok (map-get? payments { invoice-id: invoice-id, payment-seq: payment-seq }))
)

(define-read-only (get-platform-balance)
  (ok (var-get platform-balance))
)

(define-read-only (get-total-invoices)
  (ok (var-get total-invoices-submitted))
)

(define-read-only (get-advance-rate)
  (ok (var-get default-advance-rate))
)

(define-read-only (get-factoring-fee-rate)
  (ok (var-get default-factoring-fee))
)

;; Private helper functions

(define-private (calculate-advance-amount (invoice-amount uint) (advance-rate uint))
  (/ (* invoice-amount advance-rate) u100)
)

(define-private (calculate-factoring-fee (invoice-amount uint) (fee-rate uint))
  (/ (* invoice-amount fee-rate) u100)
)

;; Public functions

;; Register supplier
(define-public (register-supplier)
  (let
    (
      (supplier tx-sender)
    )
    (asserts! (is-none (map-get? suppliers { supplier: supplier })) err-already-exists)
    (map-set suppliers
      { supplier: supplier }
      {
        active: true,
        total-invoices: u0,
        total-advanced: u0,
        registration-date: stacks-block-height
      }
    )
    (ok true)
  )
)

;; Register buyer
(define-public (register-buyer (credit-rating uint))
  (let
    (
      (buyer tx-sender)
    )
    (asserts! (is-none (map-get? buyers { buyer: buyer })) err-already-exists)
    (map-set buyers
      { buyer: buyer }
      {
        active: true,
        total-invoices: u0,
        total-paid: u0,
        registration-date: stacks-block-height,
        credit-rating: credit-rating
      }
    )
    (ok true)
  )
)

;; Submit invoice for financing
(define-public (submit-invoice (buyer principal) (invoice-amount uint) (invoice-hash (buff 32)) (due-date uint))
  (let
    (
      (supplier tx-sender)
      (invoice-id (var-get next-invoice-id))
      (supplier-data (unwrap! (map-get? suppliers { supplier: supplier }) err-not-found))
    )
    (asserts! (> invoice-amount u0) err-invalid-amount)
    (asserts! (is-some (map-get? buyers { buyer: buyer })) err-not-found)
    (map-set invoices
      { invoice-id: invoice-id }
      {
        supplier: supplier,
        buyer: buyer,
        invoice-amount: invoice-amount,
        invoice-hash: invoice-hash,
        submission-date: stacks-block-height,
        due-date: due-date,
        status: "pending",
        buyer-approved: false,
        advance-amount: u0,
        factoring-fee: u0,
        payment-received: u0
      }
    )
    (map-set suppliers
      { supplier: supplier }
      (merge supplier-data { total-invoices: (+ (get total-invoices supplier-data) u1) })
    )
    (var-set next-invoice-id (+ invoice-id u1))
    (var-set total-invoices-submitted (+ (var-get total-invoices-submitted) u1))
    (ok invoice-id)
  )
)

;; Buyer approves invoice
(define-public (approve-invoice (invoice-id uint))
  (let
    (
      (invoice (unwrap! (map-get? invoices { invoice-id: invoice-id }) err-not-found))
      (buyer-data (unwrap! (map-get? buyers { buyer: tx-sender }) err-not-found))
    )
    (asserts! (is-eq tx-sender (get buyer invoice)) err-unauthorized)
    (asserts! (is-eq (get status invoice) "pending") err-invalid-status)
    (map-set invoices
      { invoice-id: invoice-id }
      (merge invoice { buyer-approved: true, status: "approved" })
    )
    (map-set buyers
      { buyer: tx-sender }
      (merge buyer-data { total-invoices: (+ (get total-invoices buyer-data) u1) })
    )
    (ok true)
  )
)

;; Advance funds to supplier
(define-public (advance-funds (invoice-id uint))
  (let
    (
      (invoice (unwrap! (map-get? invoices { invoice-id: invoice-id }) err-not-found))
      (supplier-data (unwrap! (map-get? suppliers { supplier: (get supplier invoice) }) err-not-found))
      (advance-rate (var-get default-advance-rate))
      (fee-rate (var-get default-factoring-fee))
      (advance-amt (calculate-advance-amount (get invoice-amount invoice) advance-rate))
      (factoring-fee (calculate-factoring-fee (get invoice-amount invoice) fee-rate))
      (net-advance (- advance-amt factoring-fee))
    )
    (asserts! (is-eq tx-sender contract-owner) err-owner-only)
    (asserts! (get buyer-approved invoice) err-unauthorized)
    (asserts! (is-eq (get status invoice) "approved") err-invalid-status)
    (asserts! (>= (var-get platform-balance) net-advance) err-insufficient-funds)
    ;; Update invoice
    (map-set invoices
      { invoice-id: invoice-id }
      (merge invoice 
        {
          status: "advanced",
          advance-amount: net-advance,
          factoring-fee: factoring-fee
        }
      )
    )
    ;; Update supplier
    (map-set suppliers
      { supplier: (get supplier invoice) }
      (merge supplier-data { total-advanced: (+ (get total-advanced supplier-data) net-advance) })
    )
    ;; Update platform balance
    (var-set platform-balance (- (var-get platform-balance) net-advance))
    (var-set total-funds-advanced (+ (var-get total-funds-advanced) net-advance))
    (var-set total-fees-collected (+ (var-get total-fees-collected) factoring-fee))
    ;; Record payment transaction
    (map-set payments
      { invoice-id: invoice-id, payment-seq: u1 }
      {
        payer: contract-owner,
        amount: net-advance,
        payment-date: stacks-block-height,
        payment-type: "advance"
      }
    )
    (ok net-advance)
  )
)

;; Buyer makes payment
(define-public (collect-payment (invoice-id uint) (amount uint))
  (let
    (
      (invoice (unwrap! (map-get? invoices { invoice-id: invoice-id }) err-not-found))
      (buyer-data (unwrap! (map-get? buyers { buyer: tx-sender }) err-not-found))
    )
    (asserts! (is-eq tx-sender (get buyer invoice)) err-unauthorized)
    (asserts! (is-eq (get status invoice) "advanced") err-invalid-status)
    (asserts! (>= amount (get invoice-amount invoice)) err-invalid-amount)
    ;; Update invoice
    (map-set invoices
      { invoice-id: invoice-id }
      (merge invoice 
        {
          status: "paid",
          payment-received: amount
        }
      )
    )
    ;; Update buyer
    (map-set buyers
      { buyer: tx-sender }
      (merge buyer-data { total-paid: (+ (get total-paid buyer-data) amount) })
    )
    ;; Update platform balance
    (var-set platform-balance (+ (var-get platform-balance) amount))
    ;; Record payment
    (map-set payments
      { invoice-id: invoice-id, payment-seq: u2 }
      {
        payer: tx-sender,
        amount: amount,
        payment-date: stacks-block-height,
        payment-type: "full-payment"
      }
    )
    (ok true)
  )
)

;; Settle invoice - release remaining balance to supplier
(define-public (settle-invoice (invoice-id uint))
  (let
    (
      (invoice (unwrap! (map-get? invoices { invoice-id: invoice-id }) err-not-found))
      (remaining-balance (- (get payment-received invoice) (+ (get advance-amount invoice) (get factoring-fee invoice))))
    )
    (asserts! (is-eq tx-sender contract-owner) err-owner-only)
    (asserts! (is-eq (get status invoice) "paid") err-invalid-status)
    ;; Update invoice
    (map-set invoices
      { invoice-id: invoice-id }
      (merge invoice { status: "settled" })
    )
    ;; Transfer remaining balance (would be actual transfer in production)
    (var-set platform-balance (- (var-get platform-balance) remaining-balance))
    ;; Record settlement
    (map-set payments
      { invoice-id: invoice-id, payment-seq: u3 }
      {
        payer: contract-owner,
        amount: remaining-balance,
        payment-date: stacks-block-height,
        payment-type: "settlement"
      }
    )
    (ok remaining-balance)
  )
)

;; Handle dispute
(define-public (raise-dispute (invoice-id uint) (reason (string-ascii 256)))
  (let
    (
      (invoice (unwrap! (map-get? invoices { invoice-id: invoice-id }) err-not-found))
    )
    (asserts! (or (is-eq tx-sender (get supplier invoice)) (is-eq tx-sender (get buyer invoice))) err-unauthorized)
    (map-set disputes
      { invoice-id: invoice-id }
      {
        initiator: tx-sender,
        reason: reason,
        submission-date: stacks-block-height,
        resolved: false,
        resolution-date: none
      }
    )
    (map-set invoices
      { invoice-id: invoice-id }
      (merge invoice { status: "disputed" })
    )
    (ok true)
  )
)

;; Resolve dispute
(define-public (resolve-dispute (invoice-id uint) (new-status (string-ascii 20)))
  (let
    (
      (dispute (unwrap! (map-get? disputes { invoice-id: invoice-id }) err-not-found))
      (invoice (unwrap! (map-get? invoices { invoice-id: invoice-id }) err-not-found))
    )
    (asserts! (is-eq tx-sender contract-owner) err-owner-only)
    (map-set disputes
      { invoice-id: invoice-id }
      (merge dispute { resolved: true, resolution-date: (some stacks-block-height) })
    )
    (map-set invoices
      { invoice-id: invoice-id }
      (merge invoice { status: new-status })
    )
    (ok true)
  )
)

;; Platform deposits funds
(define-public (deposit-platform-funds (amount uint))
  (begin
    (asserts! (is-eq tx-sender contract-owner) err-owner-only)
    (var-set platform-balance (+ (var-get platform-balance) amount))
    (ok true)
  )
)

;; Update advance rate
(define-public (set-advance-rate (new-rate uint))
  (begin
    (asserts! (is-eq tx-sender contract-owner) err-owner-only)
    (asserts! (<= new-rate u100) err-invalid-amount)
    (var-set default-advance-rate new-rate)
    (ok true)
  )
)

;; Update factoring fee
(define-public (set-factoring-fee (new-fee uint))
  (begin
    (asserts! (is-eq tx-sender contract-owner) err-owner-only)
    (asserts! (<= new-fee u100) err-invalid-amount)
    (var-set default-factoring-fee new-fee)
    (ok true)
  )
)

;; title: invoice-factoring-system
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

