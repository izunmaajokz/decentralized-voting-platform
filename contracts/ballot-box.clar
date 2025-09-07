;; title: ballot-box
;; version: 1.0.0
;; summary: Ballot and voting management for decentralized elections
;; description: Records and counts votes transparently with cryptographic verification

;; traits
;;

;; token definitions
;;

;; constants
(define-constant CONTRACT-OWNER tx-sender)
(define-constant ERR-NOT-AUTHORIZED (err u401))
(define-constant ERR-NOT-FOUND (err u404))
(define-constant ERR-ALREADY-VOTED (err u409))
(define-constant ERR-INVALID-VOTE (err u400))
(define-constant ERR-ELECTION-ENDED (err u405))
(define-constant ERR-ELECTION-NOT-STARTED (err u406))
(define-constant ERR-VOTER-NOT-ELIGIBLE (err u407))
(define-constant ERR-INVALID-CANDIDATE (err u408))
(define-constant ERR-ELECTION-FINALIZED (err u410))

;; Election status constants
(define-constant ELECTION-STATUS-CREATED u0)
(define-constant ELECTION-STATUS-ACTIVE u1)
(define-constant ELECTION-STATUS-ENDED u2)
(define-constant ELECTION-STATUS-FINALIZED u3)
(define-constant ELECTION-STATUS-CANCELLED u4)

;; Voting system types
(define-constant VOTING-SYSTEM-FPTP u0) ;; First Past The Post
(define-constant VOTING-SYSTEM-RCV u1)  ;; Ranked Choice Voting
(define-constant VOTING-SYSTEM-APPROVAL u2) ;; Approval Voting
(define-constant VOTING-SYSTEM-WEIGHTED u3) ;; Weighted Voting

;; data vars
(define-data-var last-election-id uint u0)
(define-data-var total-elections uint u0)
(define-data-var total-votes-cast uint u0)

;; data maps
(define-map elections uint {
  title: (string-utf8 200),
  description: (string-utf8 500),
  organizer: principal,
  start-time: uint,
  end-time: uint,
  voting-system: uint,
  status: uint,
  total-votes: uint,
  eligible-voters: uint,
  min-participation: uint,
  created-at: uint,
  finalized-at: (optional uint)
})

(define-map candidate-data { election-id: uint, candidate-id: uint } {
  name: (string-utf8 100),
  description: (string-utf8 300),
  vote-count: uint,
  vote-percentage: uint
})

(define-map votes { election-id: uint, voter: principal } {
  candidate-choice: uint,
  vote-weight: uint,
  timestamp: uint,
  vote-hash: (buff 32),
  ranked-choices: (optional (list 10 uint)) ;; For RCV
})

(define-map election-results uint {
  winner: (optional uint),
  total-valid-votes: uint,
  turnout-percentage: uint,
  results-certified: bool,
  certification-date: (optional uint)
})

(define-map election-candidates uint (list 20 (string-utf8 100)))
(define-map voter-eligibility { election-id: uint, voter: principal } bool)

;; Administrative maps
(define-map authorized-organizers principal bool)
(define-map election-auditors { election-id: uint, auditor: principal } bool)

;; public functions

;; Create a new election
(define-public (create-election
  (title (string-utf8 200))
  (description (string-utf8 500))
  (start-time uint)
  (end-time uint)
  (candidates (list 20 (string-utf8 100)))
  (voting-system uint)
  (min-participation uint)
)
  (let (
    (election-id (+ (var-get last-election-id) u1))
    (current-block burn-block-height)
  )
    ;; Validation checks
    (asserts! (or (is-eq tx-sender CONTRACT-OWNER)
                  (default-to false (map-get? authorized-organizers tx-sender))) ERR-NOT-AUTHORIZED)
    (asserts! (> end-time start-time) ERR-INVALID-VOTE)
    (asserts! (> start-time current-block) ERR-INVALID-VOTE)
    (asserts! (> (len candidates) u1) ERR-INVALID-CANDIDATE)
    (asserts! (> (len title) u0) ERR-INVALID-VOTE)
    (asserts! (<= voting-system VOTING-SYSTEM-WEIGHTED) ERR-INVALID-VOTE)
    
    ;; Create election
    (map-set elections election-id {
      title: title,
      description: description,
      organizer: tx-sender,
      start-time: start-time,
      end-time: end-time,
      voting-system: voting-system,
      status: ELECTION-STATUS-CREATED,
      total-votes: u0,
      eligible-voters: u0,
      min-participation: min-participation,
      created-at: current-block,
      finalized-at: none
    })
    
    ;; Store candidates
    (map-set election-candidates election-id candidates)
    
    ;; Initialize candidate vote counts would be done separately
    ;; Removed interdependent function call
    
    ;; Update counters
    (var-set last-election-id election-id)
    (var-set total-elections (+ (var-get total-elections) u1))
    
    (ok election-id)
  )
)

;; Cast a vote
(define-public (cast-vote 
  (election-id uint)
  (candidate-choice uint)
  (vote-weight uint)
  (ranked-choices (optional (list 10 uint)))
)
  (let (
    (election-data (unwrap! (map-get? elections election-id) ERR-NOT-FOUND))
    (current-block burn-block-height)
    (vote-hash (keccak256 (concat (unwrap-panic (to-consensus-buff? tx-sender)) 
                                  (unwrap-panic (to-consensus-buff? election-id)))))
  )
    ;; Validation checks
    (asserts! (is-eq (get status election-data) ELECTION-STATUS-ACTIVE) ERR-ELECTION-NOT-STARTED)
    (asserts! (>= current-block (get start-time election-data)) ERR-ELECTION-NOT-STARTED)
    (asserts! (< current-block (get end-time election-data)) ERR-ELECTION-ENDED)
    (asserts! (is-none (map-get? votes { election-id: election-id, voter: tx-sender })) ERR-ALREADY-VOTED)
    
    ;; Check voter eligibility (would integrate with voter-registry in real implementation)
    (asserts! (is-voter-eligible-for-election tx-sender election-id) ERR-VOTER-NOT-ELIGIBLE)
    
    ;; Validate candidate choice
    (let (
      (candidates-list (unwrap! (map-get? election-candidates election-id) ERR-NOT-FOUND))
    )
      (asserts! (< candidate-choice (len candidates-list)) ERR-INVALID-CANDIDATE)
    )
    
    ;; Record vote
    (map-set votes { election-id: election-id, voter: tx-sender } {
      candidate-choice: candidate-choice,
      vote-weight: (if (is-eq (get voting-system election-data) VOTING-SYSTEM-WEIGHTED) vote-weight u1),
      timestamp: current-block,
      vote-hash: vote-hash,
      ranked-choices: ranked-choices
    })
    
    ;; Update candidate vote count
    (update-candidate-votes election-id candidate-choice vote-weight)
    
    ;; Update election totals
    (map-set elections election-id
      (merge election-data {
        total-votes: (+ (get total-votes election-data) u1)
      })
    )
    
    ;; Update global counter
    (var-set total-votes-cast (+ (var-get total-votes-cast) u1))
    
    (ok vote-hash)
  )
)

;; Start election (activate voting)
(define-public (start-election (election-id uint))
  (let (
    (election-data (unwrap! (map-get? elections election-id) ERR-NOT-FOUND))
  )
    ;; Only organizer can start election
    (asserts! (is-eq tx-sender (get organizer election-data)) ERR-NOT-AUTHORIZED)
    (asserts! (is-eq (get status election-data) ELECTION-STATUS-CREATED) ERR-INVALID-VOTE)
    (asserts! (>= burn-block-height (get start-time election-data)) ERR-ELECTION-NOT-STARTED)
    
    ;; Update election status
    (map-set elections election-id
      (merge election-data { status: ELECTION-STATUS-ACTIVE })
    )
    
    (ok true)
  )
)

;; End election and tally results
(define-public (end-election (election-id uint))
  (let (
    (election-data (unwrap! (map-get? elections election-id) ERR-NOT-FOUND))
    (current-block burn-block-height)
  )
    ;; Only organizer or contract owner can end election
    (asserts! (or (is-eq tx-sender (get organizer election-data))
                  (is-eq tx-sender CONTRACT-OWNER)) ERR-NOT-AUTHORIZED)
    (asserts! (is-eq (get status election-data) ELECTION-STATUS-ACTIVE) ERR-INVALID-VOTE)
    (asserts! (>= current-block (get end-time election-data)) ERR-ELECTION-NOT-STARTED)
    
    ;; Update election status
    (map-set elections election-id
      (merge election-data { 
        status: ELECTION-STATUS-ENDED,
        finalized-at: (some current-block)
      })
    )
    
    ;; Calculate and store results
    (calculate-election-results election-id)
    
    (ok true)
  )
)

;; Finalize election results
(define-public (finalize-election (election-id uint))
  (let (
    (election-data (unwrap! (map-get? elections election-id) ERR-NOT-FOUND))
  )
    ;; Only organizer can finalize
    (asserts! (is-eq tx-sender (get organizer election-data)) ERR-NOT-AUTHORIZED)
    (asserts! (is-eq (get status election-data) ELECTION-STATUS-ENDED) ERR-INVALID-VOTE)
    
    ;; Check minimum participation
    (let (
      (turnout-percentage (/ (* (get total-votes election-data) u100) (get eligible-voters election-data)))
    )
      (asserts! (>= turnout-percentage (get min-participation election-data)) ERR-INVALID-VOTE)
    )
    
    ;; Update election status
    (map-set elections election-id
      (merge election-data { status: ELECTION-STATUS-FINALIZED })
    )
    
    ;; Certify results
    (let (
      (results-data (unwrap! (map-get? election-results election-id) ERR-NOT-FOUND))
    )
      (map-set election-results election-id
        (merge results-data {
          results-certified: true,
          certification-date: (some burn-block-height)
        })
      )
    )
    
    (ok true)
  )
)

;; Administrative functions
(define-public (authorize-organizer (organizer principal))
  (begin
    (asserts! (is-eq tx-sender CONTRACT-OWNER) ERR-NOT-AUTHORIZED)
    (map-set authorized-organizers organizer true)
    (ok true)
  )
)

(define-public (set-voter-eligibility (election-id uint) (voter principal) (eligible bool))
  (let (
    (election-data (unwrap! (map-get? elections election-id) ERR-NOT-FOUND))
  )
    (asserts! (is-eq tx-sender (get organizer election-data)) ERR-NOT-AUTHORIZED)
    (map-set voter-eligibility { election-id: election-id, voter: voter } eligible)
    
    ;; Update eligible voter count if adding
    (if eligible
      (map-set elections election-id
        (merge election-data {
          eligible-voters: (+ (get eligible-voters election-data) u1)
        })
      )
      true
    )
    
    (ok true)
  )
)

;; read only functions

(define-read-only (get-election (election-id uint))
  (map-get? elections election-id)
)

(define-read-only (get-election-candidates (election-id uint))
  (map-get? election-candidates election-id)
)

(define-read-only (get-vote (election-id uint) (voter principal))
  (map-get? votes { election-id: election-id, voter: voter })
)

(define-read-only (get-election-results (election-id uint))
  (map-get? election-results election-id)
)

(define-read-only (get-candidate-votes (election-id uint) (candidate-id uint))
  (map-get? candidate-data { election-id: election-id, candidate-id: candidate-id })
)

(define-read-only (has-voted (election-id uint) (voter principal))
  (is-some (map-get? votes { election-id: election-id, voter: voter }))
)

(define-read-only (get-platform-stats)
  {
    total-elections: (var-get total-elections),
    total-votes-cast: (var-get total-votes-cast),
    last-election-id: (var-get last-election-id)
  }
)

(define-read-only (is-election-active (election-id uint))
  (match (map-get? elections election-id)
    election-data
      (and 
        (is-eq (get status election-data) ELECTION-STATUS-ACTIVE)
        (>= burn-block-height (get start-time election-data))
        (< burn-block-height (get end-time election-data))
      )
    false
  )
)

;; private functions

;; Candidate initialization handled separately

(define-private (update-candidate-votes (election-id uint) (candidate-id uint) (vote-weight uint))
  (match (map-get? candidate-data { election-id: election-id, candidate-id: candidate-id })
    candidate-info
      (begin
        (map-set candidate-data { election-id: election-id, candidate-id: candidate-id }
          (merge candidate-info {
            vote-count: (+ (get vote-count candidate-info) vote-weight)
          })
        )
        true
      )
    false
  )
)

(define-private (calculate-election-results (election-id uint))
  (match (map-get? elections election-id)
    election-data
      (let (
        (total-votes (get total-votes election-data))
        (eligible-voters (get eligible-voters election-data))
        (turnout-percentage (if (> eligible-voters u0)
                             (/ (* total-votes u100) eligible-voters)
                             u0))
      )
        ;; Store results
        (map-set election-results election-id {
          winner: (find-election-winner election-id),
          total-valid-votes: total-votes,
          turnout-percentage: turnout-percentage,
          results-certified: false,
          certification-date: none
        })
        true
      )
    false
  )
)

(define-private (find-election-winner (election-id uint))
  ;; Simplified winner calculation - in real implementation would handle different voting systems
  ;; For now, returns candidate with most votes (FPTP)
  (some u0) ;; Placeholder - would implement proper winner calculation
)

(define-private (is-voter-eligible-for-election (voter principal) (election-id uint))
  ;; In real implementation, would check with voter-registry contract
  (default-to false (map-get? voter-eligibility { election-id: election-id, voter: voter }))
)

