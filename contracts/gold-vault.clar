;; title: GoldFi Tokenized Gold Vault
;; version: 1.0.0
;; summary: A tokenized gold vault system with SIP-010 fungible tokens backed by physical gold reserves
;; description: This contract manages a tokenized gold vault where users can mint GOLD tokens 
;; backed 1:1 by physical gold reserves. Features include minting, burning, transfers, 
;; vault operator management, and emergency controls.

;; SIP-010 Fungible Token Standard Implementation
;; This contract follows SIP-010 standard for fungible tokens

;; ===== TOKEN DEFINITIONS =====
(define-fungible-token gold u1000000000000)

;; ===== CONSTANTS =====
(define-constant CONTRACT_OWNER tx-sender)
(define-constant ERR_UNAUTHORIZED (err u100))
(define-constant ERR_INSUFFICIENT_BALANCE (err u101))
(define-constant ERR_INSUFFICIENT_RESERVES (err u102))
(define-constant ERR_CONTRACT_PAUSED (err u103))
(define-constant ERR_INVALID_AMOUNT (err u104))
(define-constant ERR_TRANSFER_FAILED (err u105))
(define-constant ERR_NOT_VAULT_OPERATOR (err u106))
(define-constant ERR_ALREADY_VAULT_OPERATOR (err u107))
(define-constant ERR_RESERVE_RATIO_TOO_LOW (err u108))

;; Token information constants
(define-constant TOKEN_NAME "GoldFi Token")
(define-constant TOKEN_SYMBOL "GOLD")
(define-constant TOKEN_DECIMALS u6)
(define-constant TOKEN_URI "https://goldfi.vault/token-metadata.json")

;; Minimum reserve ratio (90% - allows for 10% operational buffer)
(define-constant MIN_RESERVE_RATIO u900000)
(define-constant RATIO_PRECISION u1000000)

;; ===== DATA VARIABLES =====
(define-data-var contract-paused bool false)
(define-data-var total-gold-reserves uint u0)
(define-data-var total-fees-collected uint u0)
(define-data-var minting-fee-bps uint u50) ;; 0.5% in basis points
(define-data-var burning-fee-bps uint u50) ;; 0.5% in basis points

;; ===== DATA MAPS =====
;; Vault operators who can update gold reserves
(define-map vault-operators principal bool)


;; Transaction history for audit trail
(define-map transaction-history 
    uint 
    {
        tx-type: (string-ascii 20),
        user: principal,
        amount: uint,
        timestamp: uint,
        block-height: uint
    }
)

;; Transaction counter for history
(define-data-var transaction-counter uint u0)

;; Gold reserve deposits tracking
(define-map gold-deposits
    uint
    {
        operator: principal,
        amount: uint,
        timestamp: uint,
        verified: bool
    }
)

(define-data-var deposit-counter uint u0)

;; ===== PRIVATE FUNCTIONS =====

;; Check if contract is paused
(define-private (check-not-paused)
    (if (var-get contract-paused)
        ERR_CONTRACT_PAUSED
        (ok true)
    )
)

;; Check if caller is vault operator
(define-private (is-vault-operator-check (operator principal))
    (default-to false (map-get? vault-operators operator))
)

;; Calculate fee amount
(define-private (calculate-fee (amount uint) (fee-bps uint))
    (/ (* amount fee-bps) u10000)
)

;; Record transaction for audit trail
(define-private (record-transaction (tx-type (string-ascii 20)) (user principal) (amount uint))
    (let 
        (
            (counter (+ (var-get transaction-counter) u1))
        )
        (map-set transaction-history counter
            {
                tx-type: tx-type,
                user: user,
                amount: amount,
                timestamp: (default-to u0 (get-stacks-block-info? time (- stacks-block-height u1))),
                block-height: stacks-block-height
            }
        )
        (var-set transaction-counter counter)
        counter
    )
)


;; ===== SIP-010 STANDARD FUNCTIONS =====

;; Transfer tokens
(define-public (transfer (amount uint) (sender principal) (recipient principal) (memo (optional (buff 34))))
    (begin
        ;; Check if contract is paused
        (try! (check-not-paused))
        
        ;; Verify sender authorization
        (asserts! (or (is-eq tx-sender sender) (is-eq contract-caller sender)) ERR_UNAUTHORIZED)
        
        ;; Validate amount
        (asserts! (> amount u0) ERR_INVALID_AMOUNT)
        
        ;; Perform transfer (this handles balance checks automatically)
        (try! (ft-transfer? gold amount sender recipient))
        
        ;; Record transaction
        (record-transaction "transfer" sender amount)
        
        ;; Print memo if provided
        (match memo to-print (print to-print) 0x)
        
        (ok true)
    )
)

;; Get token name
(define-read-only (get-name)
    (ok TOKEN_NAME)
)

;; Get token symbol
(define-read-only (get-symbol)
    (ok TOKEN_SYMBOL)
)

;; Get token decimals
(define-read-only (get-decimals)
    (ok TOKEN_DECIMALS)
)

;; Get user balance
(define-read-only (get-balance (user principal))
    (ok (ft-get-balance gold user))
)

;; Get total supply
(define-read-only (get-total-supply)
    (ok (ft-get-supply gold))
)

;; Get token URI
(define-read-only (get-token-uri)
    (ok (some TOKEN_URI))
)

;; ===== VAULT MANAGEMENT FUNCTIONS =====

;; Mint tokens - only vault operators can mint by adding gold reserves
(define-public (mint-tokens (amount uint) (recipient principal))
    (let
        (
            (fee (calculate-fee amount (var-get minting-fee-bps)))
            (net-amount (- amount fee))
        )
        ;; Check if contract is paused
        (try! (check-not-paused))
        
        ;; Only vault operators can mint
        (asserts! (is-vault-operator-check tx-sender) ERR_NOT_VAULT_OPERATOR)
        
        ;; Validate amount
        (asserts! (> amount u0) ERR_INVALID_AMOUNT)
        
        ;; Check sufficient reserves for minting
        (asserts! (>= (var-get total-gold-reserves) amount) ERR_INSUFFICIENT_RESERVES)
        
        ;; Mint tokens
        (try! (ft-mint? gold net-amount recipient))
        
        ;; Update fees collected
        (var-set total-fees-collected (+ (var-get total-fees-collected) fee))
        
        ;; Record transaction
        (record-transaction "mint" recipient net-amount)
        
        (ok net-amount)
    )
)

;; Burn tokens - users can burn tokens to redeem gold
(define-public (burn-tokens (amount uint))
    (let
        (
            (fee (calculate-fee amount (var-get burning-fee-bps)))
            (net-amount (- amount fee))
        )
        ;; Check if contract is paused
        (try! (check-not-paused))
        
        ;; Validate amount
        (asserts! (> amount u0) ERR_INVALID_AMOUNT)
        
        ;; Burn tokens (this handles balance checks automatically)
        (try! (ft-burn? gold amount tx-sender))
        
        ;; Update fees collected
        (var-set total-fees-collected (+ (var-get total-fees-collected) fee))
        
        ;; Record transaction
        (record-transaction "burn" tx-sender amount)
        
        (ok net-amount)
    )
)

;; Update gold reserves - only vault operators
(define-public (update-gold-reserves (amount uint) (verified bool))
    (let
        (
            (counter (+ (var-get deposit-counter) u1))
        )
        ;; Only vault operators can update reserves
        (asserts! (is-vault-operator-check tx-sender) ERR_NOT_VAULT_OPERATOR)
        
        ;; Validate amount
        (asserts! (> amount u0) ERR_INVALID_AMOUNT)
        
        ;; Record gold deposit
        (map-set gold-deposits counter
            {
                operator: tx-sender,
                amount: amount,
                timestamp: (default-to u0 (get-stacks-block-info? time (- stacks-block-height u1))),
                verified: verified
            }
        )
        
        ;; Update deposit counter
        (var-set deposit-counter counter)
        
        ;; Update total reserves if verified
        (if verified
            (var-set total-gold-reserves (+ (var-get total-gold-reserves) amount))
            true
        )
        
        ;; Record transaction
        (record-transaction "reserve-update" tx-sender amount)
        
        (ok counter)
    )
)

;; ===== ADMIN FUNCTIONS =====

;; Add vault operator - only contract owner
(define-public (add-vault-operator (operator principal))
    (begin
        ;; Only contract owner can add operators
        (asserts! (is-eq tx-sender CONTRACT_OWNER) ERR_UNAUTHORIZED)
        
        ;; Check if already an operator
        (asserts! (not (is-vault-operator-check operator)) ERR_ALREADY_VAULT_OPERATOR)
        
        ;; Add operator
        (map-set vault-operators operator true)
        
        (ok true)
    )
)

;; Remove vault operator - only contract owner
(define-public (remove-vault-operator (operator principal))
    (begin
        ;; Only contract owner can remove operators
        (asserts! (is-eq tx-sender CONTRACT_OWNER) ERR_UNAUTHORIZED)
        
        ;; Remove operator
        (map-delete vault-operators operator)
        
        (ok true)
    )
)

;; Pause contract - only contract owner or vault operators
(define-public (pause-contract)
    (begin
        ;; Only contract owner or vault operators can pause
        (asserts! (or (is-eq tx-sender CONTRACT_OWNER) (is-vault-operator-check tx-sender)) ERR_UNAUTHORIZED)
        
        (var-set contract-paused true)
        (ok true)
    )
)

;; Unpause contract - only contract owner
(define-public (unpause-contract)
    (begin
        ;; Only contract owner can unpause
        (asserts! (is-eq tx-sender CONTRACT_OWNER) ERR_UNAUTHORIZED)
        
        (var-set contract-paused false)
        (ok true)
    )
)

;; Update minting fee - only contract owner
(define-public (set-minting-fee (fee-bps uint))
    (begin
        ;; Only contract owner can update fees
        (asserts! (is-eq tx-sender CONTRACT_OWNER) ERR_UNAUTHORIZED)
        
        ;; Validate fee (max 10%)
        (asserts! (<= fee-bps u1000) ERR_INVALID_AMOUNT)
        
        (var-set minting-fee-bps fee-bps)
        (ok true)
    )
)

;; Update burning fee - only contract owner
(define-public (set-burning-fee (fee-bps uint))
    (begin
        ;; Only contract owner can update fees
        (asserts! (is-eq tx-sender CONTRACT_OWNER) ERR_UNAUTHORIZED)
        
        ;; Validate fee (max 10%)
        (asserts! (<= fee-bps u1000) ERR_INVALID_AMOUNT)
        
        (var-set burning-fee-bps fee-bps)
        (ok true)
    )
)

;; ===== READ-ONLY FUNCTIONS =====

;; Check if user is vault operator
(define-read-only (is-vault-operator (operator principal))
    (is-vault-operator-check operator)
)

;; Get gold reserves
(define-read-only (get-gold-reserves)
    (var-get total-gold-reserves)
)

;; Get reserve ratio (reserves / total supply)
(define-read-only (get-reserve-ratio)
    (let
        (
            (supply (ft-get-supply gold))
            (reserves (var-get total-gold-reserves))
        )
        (if (is-eq supply u0)
            RATIO_PRECISION
            (/ (* reserves RATIO_PRECISION) supply)
        )
    )
)

;; Check if contract is paused
(define-read-only (is-contract-paused)
    (var-get contract-paused)
)

;; Get fees collected
(define-read-only (get-total-fees-collected)
    (var-get total-fees-collected)
)

;; Get minting fee
(define-read-only (get-minting-fee)
    (var-get minting-fee-bps)
)

;; Get burning fee
(define-read-only (get-burning-fee)
    (var-get burning-fee-bps)
)

;; Get transaction history
(define-read-only (get-transaction (tx-id uint))
    (map-get? transaction-history tx-id)
)

;; Get gold deposit information
(define-read-only (get-gold-deposit (deposit-id uint))
    (map-get? gold-deposits deposit-id)
)

;; Get contract owner
(define-read-only (get-contract-owner)
    CONTRACT_OWNER
)

;; Get token info for SIP-010 compliance
(define-read-only (get-token-info)
    {
        name: TOKEN_NAME,
        symbol: TOKEN_SYMBOL,
        decimals: TOKEN_DECIMALS,
        total-supply: (ft-get-supply gold)
    }
)

;; Initialize contract - set deployer as first vault operator
(begin
    (map-set vault-operators CONTRACT_OWNER true)
)
