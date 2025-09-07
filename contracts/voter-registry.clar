;; title: voter-registry
;; version: 1.0.0
;; summary: Voter registration and identity management for decentralized voting
;; description: Manages voter eligibility, registration, and authentication for secure democratic processes

;; traits
;;

;; token definitions
;;

;; constants
(define-constant CONTRACT-OWNER tx-sender)
(define-constant ERR-NOT-AUTHORIZED (err u401))
(define-constant ERR-NOT-FOUND (err u404))
(define-constant ERR-ALREADY-REGISTERED (err u409))
(define-constant ERR-INVALID-VOTER (err u400))
(define-constant ERR-REGISTRATION-CLOSED (err u405))
(define-constant ERR-INSUFFICIENT-AGE (err u406))
(define-constant ERR-VOTER-SUSPENDED (err u407))
(define-constant ERR-INVALID-CREDENTIALS (err u408))

;; Registration status constants
(define-constant VOTER-STATUS-PENDING u0)
(define-constant VOTER-STATUS-APPROVED u1)
(define-constant VOTER-STATUS-REJECTED u2)
(define-constant VOTER-STATUS-SUSPENDED u3)
(define-constant VOTER-STATUS-INACTIVE u4)

;; Minimum voting age
(define-constant MINIMUM-VOTING-AGE u18)
(define-constant REGISTRATION-FEE u1000000) ;; 1 STX registration fee

;; data vars
(define-data-var total-registered-voters uint u0)
(define-data-var registration-open bool true)
(define-data-var last-voter-id uint u0)
(define-data-var registration-fee uint REGISTRATION-FEE)

;; data maps
(define-map voters principal {
  voter-id: uint,
  name: (string-utf8 100),
  email: (string-utf8 100),
  age: uint,
  registration-date: uint,
  status: uint,
  verification-hash: (buff 32),
  participation-count: uint,
  last-vote-date: (optional uint),
  reputation-score: uint
})

(define-map voter-credentials uint {
  voter: principal,
  public-key: (buff 33),
  credential-hash: (buff 32),
  issued-date: uint,
  expiry-date: uint,
  is-valid: bool
})

(define-map voter-participation principal {
  elections-participated: uint,
  total-votes-cast: uint,
  first-vote-date: (optional uint),
  average-participation: uint,
  streak-count: uint
})

(define-map election-eligibility { election-id: uint, voter: principal } bool)
(define-map voter-eligibility-criteria uint {
  min-age: uint,
  max-age: uint,
  min-reputation: uint,
  required-verification: bool,
  geographic-restriction: (optional (string-utf8 50))
})

;; Administrative maps
(define-map authorized-verifiers principal bool)
(define-map suspended-voters principal {
  suspension-date: uint,
  reason: (string-utf8 200),
  duration: uint
})

;; public functions

;; Register a new voter
(define-public (register-voter 
  (name (string-utf8 100))
  (email (string-utf8 100))
  (age uint)
  (verification-data (buff 32))
)
  (let (
    (voter-id (+ (var-get last-voter-id) u1))
    (current-block burn-block-height)
  )
    ;; Validation checks
    (asserts! (var-get registration-open) ERR-REGISTRATION-CLOSED)
    (asserts! (is-none (map-get? voters tx-sender)) ERR-ALREADY-REGISTERED)
    (asserts! (>= age MINIMUM-VOTING-AGE) ERR-INSUFFICIENT-AGE)
    (asserts! (> (len name) u0) ERR-INVALID-VOTER)
    (asserts! (> (len email) u0) ERR-INVALID-VOTER)
    (asserts! (>= (stx-get-balance tx-sender) (var-get registration-fee)) ERR-INVALID-VOTER)
    
    ;; Pay registration fee
    (try! (stx-transfer? (var-get registration-fee) tx-sender CONTRACT-OWNER))
    
    ;; Register voter
    (map-set voters tx-sender {
      voter-id: voter-id,
      name: name,
      email: email,
      age: age,
      registration-date: current-block,
      status: VOTER-STATUS-PENDING,
      verification-hash: verification-data,
      participation-count: u0,
      last-vote-date: none,
      reputation-score: u100 ;; Starting reputation
    })
    
    ;; Initialize participation tracking
    (map-set voter-participation tx-sender {
      elections-participated: u0,
      total-votes-cast: u0,
      first-vote-date: none,
      average-participation: u0,
      streak-count: u0
    })
    
    ;; Update counters
    (var-set last-voter-id voter-id)
    (var-set total-registered-voters (+ (var-get total-registered-voters) u1))
    
    (ok voter-id)
  )
)

;; Verify and approve voter registration
(define-public (verify-voter (voter principal) (approved bool))
  (let (
    (voter-data (unwrap! (map-get? voters voter) ERR-NOT-FOUND))
  )
    ;; Only authorized verifiers can approve
    (asserts! (or (is-eq tx-sender CONTRACT-OWNER)
                  (default-to false (map-get? authorized-verifiers tx-sender))) ERR-NOT-AUTHORIZED)
    (asserts! (is-eq (get status voter-data) VOTER-STATUS-PENDING) ERR-INVALID-VOTER)
    
    ;; Update voter status
    (map-set voters voter
      (merge voter-data {
        status: (if approved VOTER-STATUS-APPROVED VOTER-STATUS-REJECTED)
      })
    )
    
    ;; Issue credentials if approved
    (if approved
      (let (
        (credential-hash (keccak256 (unwrap-panic (to-consensus-buff? voter))))
        (demo-key 0x0123456789abcdef0123456789abcdef01234567)
      )
        (map-set voter-credentials (get voter-id voter-data) {
          voter: voter,
          public-key: demo-key,
          credential-hash: credential-hash,
          issued-date: burn-block-height,
          expiry-date: (+ burn-block-height u525600), ;; 1 year expiry
          is-valid: true
        })
        true
      )
      true
    )
    
    (ok approved)
  )
)

;; Update voter participation after voting
(define-public (record-vote-participation (voter principal) (election-id uint))
  (let (
    (voter-data (unwrap! (map-get? voters voter) ERR-NOT-FOUND))
    (participation-data (unwrap! (map-get? voter-participation voter) ERR-NOT-FOUND))
  )
    ;; Only authorized contracts can record participation
    (asserts! (or (is-eq tx-sender CONTRACT-OWNER)
                  (is-contract-caller)) ERR-NOT-AUTHORIZED)
    (asserts! (is-eq (get status voter-data) VOTER-STATUS-APPROVED) ERR-VOTER-SUSPENDED)
    
    ;; Update voter record
    (map-set voters voter
      (merge voter-data {
        participation-count: (+ (get participation-count voter-data) u1),
        last-vote-date: (some burn-block-height),
        reputation-score: (+ (get reputation-score voter-data) u10) ;; Increase reputation
      })
    )
    
    ;; Update participation tracking
    (let (
      (new-total-votes (+ (get total-votes-cast participation-data) u1))
      (new-elections (+ (get elections-participated participation-data) u1))
      (first-vote (if (is-none (get first-vote-date participation-data))
                   (some burn-block-height)
                   (get first-vote-date participation-data)))
    )
      (map-set voter-participation voter
        (merge participation-data {
          elections-participated: new-elections,
          total-votes-cast: new-total-votes,
          first-vote-date: first-vote,
          streak-count: (+ (get streak-count participation-data) u1)
        })
      )
    )
    
    ;; Mark eligible for this election
    (map-set election-eligibility { election-id: election-id, voter: voter } true)
    
    (ok true)
  )
)

;; Suspend voter for violations
(define-public (suspend-voter (voter principal) (reason (string-utf8 200)) (duration uint))
  (let (
    (voter-data (unwrap! (map-get? voters voter) ERR-NOT-FOUND))
  )
    ;; Only authorized personnel can suspend voters
    (asserts! (is-eq tx-sender CONTRACT-OWNER) ERR-NOT-AUTHORIZED)
    
    ;; Update voter status
    (map-set voters voter
      (merge voter-data { status: VOTER-STATUS-SUSPENDED })
    )
    
    ;; Record suspension details
    (map-set suspended-voters voter {
      suspension-date: burn-block-height,
      reason: reason,
      duration: duration
    })
    
    (ok true)
  )
)

;; Reactivate suspended voter
(define-public (reactivate-voter (voter principal))
  (let (
    (voter-data (unwrap! (map-get? voters voter) ERR-NOT-FOUND))
    (suspension-data (unwrap! (map-get? suspended-voters voter) ERR-NOT-FOUND))
  )
    ;; Only contract owner can reactivate
    (asserts! (is-eq tx-sender CONTRACT-OWNER) ERR-NOT-AUTHORIZED)
    (asserts! (is-eq (get status voter-data) VOTER-STATUS-SUSPENDED) ERR-INVALID-VOTER)
    
    ;; Check if suspension period has passed
    (asserts! (> burn-block-height 
                (+ (get suspension-date suspension-data) (get duration suspension-data))) ERR-VOTER-SUSPENDED)
    
    ;; Reactivate voter
    (map-set voters voter
      (merge voter-data { status: VOTER-STATUS-APPROVED })
    )
    
    ;; Remove suspension record
    (map-delete suspended-voters voter)
    
    (ok true)
  )
)

;; Administrative functions
(define-public (set-registration-status (open bool))
  (begin
    (asserts! (is-eq tx-sender CONTRACT-OWNER) ERR-NOT-AUTHORIZED)
    (var-set registration-open open)
    (ok true)
  )
)

(define-public (set-registration-fee (new-fee uint))
  (begin
    (asserts! (is-eq tx-sender CONTRACT-OWNER) ERR-NOT-AUTHORIZED)
    (var-set registration-fee new-fee)
    (ok true)
  )
)

(define-public (authorize-verifier (verifier principal))
  (begin
    (asserts! (is-eq tx-sender CONTRACT-OWNER) ERR-NOT-AUTHORIZED)
    (map-set authorized-verifiers verifier true)
    (ok true)
  )
)

;; read only functions

(define-read-only (get-voter-info (voter principal))
  (map-get? voters voter)
)

(define-read-only (get-voter-participation (voter principal))
  (map-get? voter-participation voter)
)

(define-read-only (get-voter-credentials (voter-id uint))
  (map-get? voter-credentials voter-id)
)

(define-read-only (is-voter-eligible (voter principal) (election-id uint))
  (match (map-get? voters voter)
    voter-data
      (and 
        (is-eq (get status voter-data) VOTER-STATUS-APPROVED)
        (is-none (map-get? suspended-voters voter))
        (> (get reputation-score voter-data) u50) ;; Minimum reputation requirement
      )
    false
  )
)

(define-read-only (get-registry-stats)
  {
    total-registered: (var-get total-registered-voters),
    registration-open: (var-get registration-open),
    registration-fee: (var-get registration-fee),
    last-voter-id: (var-get last-voter-id)
  }
)

(define-read-only (has-voted-in-election (voter principal) (election-id uint))
  (default-to false (map-get? election-eligibility { election-id: election-id, voter: voter }))
)

(define-read-only (get-voter-reputation (voter principal))
  (match (map-get? voters voter)
    voter-data (some (get reputation-score voter-data))
    none
  )
)

;; private functions

(define-private (get-private-key-for-demo)
  ;; In a real implementation, this would use proper key management
  ;; This is just for demonstration purposes
  (some 0x01)
)

(define-private (is-contract-caller)
  ;; Check if the caller is an authorized contract
  ;; In a real implementation, this would verify contract addresses
  false
)

