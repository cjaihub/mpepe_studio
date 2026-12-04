/**
 * One clean adapter for every card partner (the bank or card company that
 * issues Oneova Visa cards for us). No Firestore here.
 *
 * How Oneova cards work with any partner:
 *   - The card has no money of its own at the partner. For each purchase the
 *     partner asks Oneova (webhook) to say yes or no, and our ledger moves the
 *     money. So the Oneova balance (and the optional card pocket) is the only
 *     balance, and test money and real money stay apart in our ledger.
 *   - Card numbers, security codes and PINs never touch Oneova's servers or
 *     storage. The partner shows them in its own secure display.
 *
 * Today only the test partner exists (testCardPartner.ts): it makes test
 * cards, has no real card numbers and moves no money. A real partner adds one
 * file that implements [CardPartner]; nothing else changes.
 */

export type PartnerId = 'test' | 'partner_a' | 'partner_b';
export type CardStatus = 'active' | 'frozen' | 'closed';
export type CardBrand = 'visa' | 'mastercard';

export interface CardLimits {
  /** Largest single purchase, minor units. */
  perTxMinor: number;
  /** All purchases in one UTC day, minor units. */
  dailyMinor: number;
}

export interface NewCard {
  /** Our card id; the partner's idempotency key (a retry never makes two cards). */
  reference: string;
  uid: string;
  nameOnCard: string;
  currency: string;
  limits: CardLimits;
}

/** Everything Oneova keeps about a card. Nothing secret. */
export interface IssuedCard {
  partnerCardId: string;
  last4: string;
  expMonth: number;
  expYear: number;
  brand: CardBrand;
}

export type PartnerResult<T> =
  | { kind: 'ok'; value: T }
  | { kind: 'rejected'; reason: string; retryable: boolean }
  | { kind: 'unknown'; reason: string };

/**
 * How the app shows the card details after face or fingerprint:
 *   secure_view  the partner's own secure page, opened for a few seconds;
 *                the numbers go from the partner straight to the screen
 *   test         the test partner's made-up details, clearly marked TEST;
 *                not a card number on any network
 */
export type CardDetailsView =
  | { type: 'secure_view'; url: string; token: string; expiresAt: number }
  | { type: 'test'; number: string; securityCode: string; expMonth: number; expYear: number; nameOnCard: string; expiresAt: number };

/** One message from the partner, already checked and cleaned. Amounts are positive minor units. */
export interface CardEvent {
  type: 'purchase.request' | 'purchase.reversed' | 'purchase.refunded' | 'purchase.settled';
  eventId: string;
  purchaseId: string;
  partnerCardId: string;
  amountMinor: number;
  currency: string;
  merchant: string;
  /** Two-letter country of the shop, when the partner sends it. */
  merchantCountry: string | null;
  /** Online purchase (no card present). */
  online: boolean;
}

export interface PurchaseDecision {
  approve: boolean;
  reason: string;
}

export interface CardPartner {
  id: PartnerId;
  /** True for test partners: their cards are test cards on test money only. */
  test: boolean;
  supports(currency: string): boolean;

  createCard(req: NewCard): Promise<PartnerResult<IssuedCard>>;
  setStatus(partnerCardId: string, status: CardStatus): Promise<PartnerResult<CardStatus>>;
  setLimits(partnerCardId: string, limits: CardLimits): Promise<PartnerResult<CardLimits>>;
  /** Opened only after the owner's face or fingerprint approval. */
  detailsView(card: IssuedCard, nameOnCard: string): Promise<PartnerResult<CardDetailsView>>;

  /** True only when the message really came from the partner (signature checked on the raw body). */
  verifyWebhook(headers: Record<string, string | string[] | undefined>, rawBody: Buffer): boolean;
  /** A checked body → one event; null for messages we ignore. Never returns card secrets. */
  parseWebhook(body: unknown): CardEvent | null;
  /** The HTTP reply the partner expects for a purchase decision. */
  decisionReply(decision: PurchaseDecision): { status: number; body: unknown };
}
