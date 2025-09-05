;; Temporal IP Rights Marketplace Smart Contract
;; Allows creators to mint time-limited IP rights as NFTs and trade them
;; Uses explicit timestamp validation instead of block-height

;; Constants
(define-constant CONTRACT-OWNER tx-sender)
(define-constant ERR-NOT-AUTHORIZED (err u401))
(define-constant ERR-NOT-FOUND (err u404))
(define-constant ERR-ALREADY-EXISTS (err u409))
(define-constant ERR-INVALID-PRICE (err u400))
(define-constant ERR-INSUFFICIENT-FUNDS (err u402))
(define-constant ERR-EXPIRED (err u403))
(define-constant ERR-NOT-EXPIRED (err u406))
(define-constant ERR-INVALID-DURATION (err u407))
(define-constant ERR-INVALID-TIMESTAMP (err u408))

;; Data Variables
(define-data-var token-id-nonce uint u0)
(define-data-var marketplace-fee-percentage uint u250) ;; 2.5% in basis points

;; Maps
(define-map ip-rights 
  uint 
  {
    creator: principal,
    title: (string-ascii 256),
    description: (string-utf8 1024),
    ip-type: (string-ascii 64), ;; "patent", "trademark", "copyright", "trade-secret"
    creation-timestamp: uint,
    expiry-timestamp: uint,
    metadata-uri: (optional (string-utf8 256))
  }
)

(define-map token-ownership uint principal)

(define-map marketplace-listings
  uint
  {
    seller: principal,
    price: uint,
    listed-at-timestamp: uint
  }
)

(define-map royalty-info
  uint
  {
    creator: principal,
    royalty-percentage: uint ;; In basis points (100 = 1%)
  }
)

(define-map authorized-operators 
  {owner: principal, operator: principal}
  bool
)

;; Track token expiration status explicitly
(define-map token-expiration-status
  uint
  {
    is-expired: bool,
    expired-at-timestamp: uint,
    verified-by: principal
  }
)

;; Private Functions
(define-private (get-next-token-id)
  (begin
    (var-set token-id-nonce (+ (var-get token-id-nonce) u1))
    (var-get token-id-nonce)
  )
)

(define-private (is-owner-or-operator (token-id uint) (user principal))
  (let ((owner (unwrap! (map-get? token-ownership token-id) false)))
    (or 
      (is-eq owner user)
      (default-to false (map-get? authorized-operators {owner: owner, operator: user}))
    )
  )
)

(define-private (calculate-fee (amount uint) (fee-percentage uint))
  (/ (* amount fee-percentage) u10000)
)

(define-private (is-valid-timestamp (timestamp uint))
  (and (> timestamp u0) (< timestamp u4102444800)) ;; Before year 2100
)

;; Read-only Functions
(define-read-only (get-token-info (token-id uint))
  (map-get? ip-rights token-id)
)

(define-read-only (get-token-owner (token-id uint))
  (map-get? token-ownership token-id)
)

(define-read-only (get-listing (token-id uint))
  (map-get? marketplace-listings token-id)
)

(define-read-only (get-expiration-status (token-id uint))
  (map-get? token-expiration-status token-id)
)

(define-read-only (check-if-expired-by-timestamp (token-id uint) (current-timestamp uint))
  (match (map-get? ip-rights token-id)
    ip-info 
    (let ((expiry (get expiry-timestamp ip-info)))
      (>= current-timestamp expiry)
    )
    true ;; If token doesn't exist, consider it expired
  )
)

(define-read-only (get-royalty-info (token-id uint))
  (map-get? royalty-info token-id)
)

(define-read-only (get-marketplace-fee)
  (var-get marketplace-fee-percentage)
)

(define-read-only (is-authorized-operator (owner principal) (operator principal))
  (default-to false (map-get? authorized-operators {owner: owner, operator: operator}))
)

(define-read-only (get-total-supply)
  (var-get token-id-nonce)
)

(define-read-only (get-token-expiry-timestamp (token-id uint))
  (match (map-get? ip-rights token-id)
    ip-info (some (get expiry-timestamp ip-info))
    none
  )
)

;; Public Functions

;; Mint new temporal IP rights
(define-public (mint-ip-rights 
  (title (string-ascii 256))
  (description (string-utf8 1024))
  (ip-type (string-ascii 64))
  (creation-timestamp uint)
  (expiry-timestamp uint)
  (royalty-percentage uint)
  (metadata-uri (optional (string-utf8 256)))
)
  (let (
    (token-id (get-next-token-id))
  )
    (asserts! (is-valid-timestamp creation-timestamp) ERR-INVALID-TIMESTAMP)
    (asserts! (is-valid-timestamp expiry-timestamp) ERR-INVALID-TIMESTAMP)
    (asserts! (> expiry-timestamp creation-timestamp) ERR-INVALID-DURATION)
    (asserts! (<= royalty-percentage u1000) ERR-INVALID-PRICE) ;; Max 10% royalty
    
    (map-set ip-rights token-id {
      creator: tx-sender,
      title: title,
      description: description,
      ip-type: ip-type,
      creation-timestamp: creation-timestamp,
      expiry-timestamp: expiry-timestamp,
      metadata-uri: metadata-uri
    })
    
    (map-set token-ownership token-id tx-sender)
    
    (map-set royalty-info token-id {
      creator: tx-sender,
      royalty-percentage: royalty-percentage
    })
    
    (print {
      event: "ip-rights-minted",
      token-id: token-id,
      creator: tx-sender,
      title: title,
      expiry-timestamp: expiry-timestamp
    })
    
    (ok token-id)
  )
)

;; Mark token as expired (anyone can call with valid timestamp proof)
(define-public (mark-token-expired (token-id uint) (current-timestamp uint))
  (let ((ip-info (unwrap! (map-get? ip-rights token-id) ERR-NOT-FOUND)))
    (asserts! (is-valid-timestamp current-timestamp) ERR-INVALID-TIMESTAMP)
    (asserts! (>= current-timestamp (get expiry-timestamp ip-info)) ERR-NOT-EXPIRED)
    
    ;; Only mark if not already marked as expired
    (asserts! (is-none (map-get? token-expiration-status token-id)) ERR-ALREADY-EXISTS)
    
    (map-set token-expiration-status token-id {
      is-expired: true,
      expired-at-timestamp: current-timestamp,
      verified-by: tx-sender
    })
    
    ;; Remove any marketplace listing
    (map-delete marketplace-listings token-id)
    
    (print {
      event: "token-marked-expired",
      token-id: token-id,
      expired-at: current-timestamp,
      marked-by: tx-sender
    })
    
    (ok true)
  )
)

;; Check if token is marked as expired
(define-read-only (is-token-marked-expired (token-id uint))
  (match (map-get? token-expiration-status token-id)
    status (get is-expired status)
    false
  )
)

;; Transfer token ownership (with timestamp validation)
(define-public (transfer (token-id uint) (sender principal) (recipient principal) (current-timestamp uint))
  (begin
    (asserts! (is-owner-or-operator token-id tx-sender) ERR-NOT-AUTHORIZED)
    (asserts! (is-some (map-get? ip-rights token-id)) ERR-NOT-FOUND)
    (asserts! (is-valid-timestamp current-timestamp) ERR-INVALID-TIMESTAMP)
    
    ;; Check if token should be expired based on timestamp
    (asserts! (not (check-if-expired-by-timestamp token-id current-timestamp)) ERR-EXPIRED)
    
    ;; Check if already marked as expired
    (asserts! (not (is-token-marked-expired token-id)) ERR-EXPIRED)
    
    ;; Remove any existing listing
    (map-delete marketplace-listings token-id)
    
    ;; Transfer ownership
    (map-set token-ownership token-id recipient)
    
    (print {
      event: "transfer",
      token-id: token-id,
      from: sender,
      to: recipient,
      timestamp: current-timestamp
    })
    
    (ok true)
  )
)

;; List token for sale (with timestamp validation)
(define-public (list-for-sale (token-id uint) (price uint) (current-timestamp uint))
  (begin
    (asserts! (is-owner-or-operator token-id tx-sender) ERR-NOT-AUTHORIZED)
    (asserts! (is-some (map-get? ip-rights token-id)) ERR-NOT-FOUND)
    (asserts! (is-valid-timestamp current-timestamp) ERR-INVALID-TIMESTAMP)
    (asserts! (> price u0) ERR-INVALID-PRICE)
    
    ;; Check if token should be expired based on timestamp
    (asserts! (not (check-if-expired-by-timestamp token-id current-timestamp)) ERR-EXPIRED)
    
    ;; Check if already marked as expired
    (asserts! (not (is-token-marked-expired token-id)) ERR-EXPIRED)
    
    (map-set marketplace-listings token-id {
      seller: tx-sender,
      price: price,
      listed-at-timestamp: current-timestamp
    })
    
    (print {
      event: "listed-for-sale",
      token-id: token-id,
      seller: tx-sender,
      price: price,
      timestamp: current-timestamp
    })
    
    (ok true)
  )
)

;; Remove listing
(define-public (unlist (token-id uint))
  (let ((listing (unwrap! (map-get? marketplace-listings token-id) ERR-NOT-FOUND)))
    (asserts! (is-eq (get seller listing) tx-sender) ERR-NOT-AUTHORIZED)
    
    (map-delete marketplace-listings token-id)
    
    (print {
      event: "unlisted",
      token-id: token-id,
      seller: tx-sender
    })
    
    (ok true)
  )
)

;; Purchase listed token (with timestamp validation)
(define-public (purchase (token-id uint) (current-timestamp uint))
  (let (
    (listing (unwrap! (map-get? marketplace-listings token-id) ERR-NOT-FOUND))
    (seller (get seller listing))
    (price (get price listing))
    (marketplace-fee (calculate-fee price (var-get marketplace-fee-percentage)))
    (royalty (unwrap! (map-get? royalty-info token-id) ERR-NOT-FOUND))
    (royalty-fee (calculate-fee price (get royalty-percentage royalty)))
    (creator (get creator royalty))
    (seller-amount (- (- price marketplace-fee) royalty-fee))
  )
    (asserts! (is-some (map-get? ip-rights token-id)) ERR-NOT-FOUND)
    (asserts! (is-valid-timestamp current-timestamp) ERR-INVALID-TIMESTAMP)
    (asserts! (not (is-eq seller tx-sender)) ERR-NOT-AUTHORIZED)
    
    ;; Check if token should be expired based on timestamp
    (asserts! (not (check-if-expired-by-timestamp token-id current-timestamp)) ERR-EXPIRED)
    
    ;; Check if already marked as expired
    (asserts! (not (is-token-marked-expired token-id)) ERR-EXPIRED)
    
    ;; Transfer STX to seller
    (try! (stx-transfer? seller-amount tx-sender seller))
    
    ;; Transfer marketplace fee to contract owner
    (try! (stx-transfer? marketplace-fee tx-sender CONTRACT-OWNER))
    
    ;; Transfer royalty to creator (if different from seller)
    (if (not (is-eq creator seller))
      (try! (stx-transfer? royalty-fee tx-sender creator))
      true
    )
    
    ;; Transfer token ownership
    (map-set token-ownership token-id tx-sender)
    
    ;; Remove listing
    (map-delete marketplace-listings token-id)
    
    (print {
      event: "purchase",
      token-id: token-id,
      buyer: tx-sender,
      seller: seller,
      price: price,
      timestamp: current-timestamp
    })
    
    (ok true)
  )
)

;; Set operator authorization
(define-public (set-approval-for-all (operator principal) (approved bool))
  (begin
    (if approved
      (map-set authorized-operators {owner: tx-sender, operator: operator} true)
      (map-delete authorized-operators {owner: tx-sender, operator: operator})
    )
    
    (print {
      event: "approval-for-all",
      owner: tx-sender,
      operator: operator,
      approved: approved
    })
    
    (ok true)
  )
)

;; Burn expired tokens (only after being marked as expired)
(define-public (burn-expired-token (token-id uint))
  (let ((ip-info (unwrap! (map-get? ip-rights token-id) ERR-NOT-FOUND)))
    (asserts! (is-token-marked-expired token-id) ERR-NOT-EXPIRED)
    
    ;; Clean up all maps
    (map-delete ip-rights token-id)
    (map-delete token-ownership token-id)
    (map-delete marketplace-listings token-id)
    (map-delete royalty-info token-id)
    (map-delete token-expiration-status token-id)
    
    (print {
      event: "token-burned",
      token-id: token-id,
      burned-by: tx-sender
    })
    
    (ok true)
  )
)

;; Admin function to update marketplace fee
(define-public (set-marketplace-fee (new-fee uint))
  (begin
    (asserts! (is-eq tx-sender CONTRACT-OWNER) ERR-NOT-AUTHORIZED)
    (asserts! (<= new-fee u1000) ERR-INVALID-PRICE) ;; Max 10%
    
    (var-set marketplace-fee-percentage new-fee)
    
    (print {
      event: "marketplace-fee-updated",
      new-fee: new-fee
    })
    
    (ok true)
  )
)

;; Emergency function to force expire a token (only contract owner)
(define-public (admin-force-expire-token (token-id uint) (current-timestamp uint))
  (begin
    (asserts! (is-eq tx-sender CONTRACT-OWNER) ERR-NOT-AUTHORIZED)
    (asserts! (is-some (map-get? ip-rights token-id)) ERR-NOT-FOUND)
    (asserts! (is-valid-timestamp current-timestamp) ERR-INVALID-TIMESTAMP)
    
    (map-set token-expiration-status token-id {
      is-expired: true,
      expired-at-timestamp: current-timestamp,
      verified-by: tx-sender
    })
    
    ;; Remove any marketplace listing
    (map-delete marketplace-listings token-id)
    
    (print {
      event: "admin-force-expired",
      token-id: token-id,
      timestamp: current-timestamp
    })
    
    (ok true)
  )
)

;; Get detailed token information including ownership and listing status
(define-read-only (get-token-details (token-id uint))
  (match (map-get? ip-rights token-id)
    ip-info 
    (ok {
      ip-info: ip-info,
      owner: (map-get? token-ownership token-id),
      listing: (map-get? marketplace-listings token-id),
      royalty: (map-get? royalty-info token-id),
      expiration-status: (map-get? token-expiration-status token-id)
    })
    ERR-NOT-FOUND
  )
)