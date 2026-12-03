/**
 * The test card partner: makes Oneova test cards so the whole card feature can
 * be built and tried before a real partner signs. It has no real card numbers
 * and moves no money:
 *   - every card it makes is a test card and only ever spends test money
 *   - the details it shows start with 0000 (no card network uses 0), are
 *     marked TEST, are made up on the spot from the card id and never stored
 *   - test purchases come from the app's "Try a test purchase" button, which
 *     runs the same checks a real shop purchase will
 *
 * Messages from the partner (for webhook tests) are signed with HMAC-SHA256 in
 * `x-oneova-signature`, using CARD_TEST_WEBHOOK_SECRET.
 */
import * as crypto from 'crypto';
import { hmacValid, header } from './cardLogic';
import {
  CardDetailsView, CardEvent, CardLimits, CardPartner, CardStatus, IssuedCard, NewCard, PartnerResult, PurchaseDecision,
} from './cardPartner';

export const TEST_DETAILS_SECONDS = 30;

const hash = (s: string) => crypto.createHash('sha256').update(s).digest();

/** Made-up details for a test card: 0000 0000 0000 + last 4, a made-up security code. */
export function testDetails(partnerCardId: string, last4: string, expMonth: number, expYear: number, nameOnCard: string, now = Date.now()): CardDetailsView {
  const h = hash(`details:${partnerCardId}`);
  return {
    type: 'test',
    number: `0000 0000 0000 ${last4}`,
    securityCode: String(h.readUInt16BE(0) % 1000).padStart(3, '0'),
    expMonth,
    expYear,
    nameOnCard,
    expiresAt: now + TEST_DETAILS_SECONDS * 1000,
  };
}

/** The test card's public details, from our reference alone (so a retry gives the same card). */
export function testCard(reference: string, now = Date.now()): IssuedCard {
  const h = hash(`card:${reference}`);
  return {
    partnerCardId: `tc_${h.toString('hex').slice(0, 24)}`,
    last4: String(h.readUInt16BE(0) % 10000).padStart(4, '0'),
    expMonth: 1 + (h[2] % 12),
    expYear: new Date(now).getUTCFullYear() + 4,
    brand: 'visa',
  };
}

export class TestCardPartner implements CardPartner {
  readonly id = 'test' as const;
  readonly test = true;

  constructor(private readonly webhookSecret: string | null = null) {}

  supports(currency: string): boolean {
    return /^[A-Z]{3}$/.test(currency);
  }

  async createCard(req: NewCard): Promise<PartnerResult<IssuedCard>> {
    return { kind: 'ok', value: testCard(req.reference) };
  }

  // The test partner keeps nothing: Oneova's own card record is the truth.
  async setStatus(_partnerCardId: string, status: CardStatus): Promise<PartnerResult<CardStatus>> {
    return { kind: 'ok', value: status };
  }

  async setLimits(_partnerCardId: string, limits: CardLimits): Promise<PartnerResult<CardLimits>> {
    return { kind: 'ok', value: limits };
  }

  async detailsView(card: IssuedCard, nameOnCard: string): Promise<PartnerResult<CardDetailsView>> {
    if (!card.partnerCardId.startsWith('tc_')) return { kind: 'rejected', reason: 'not a test card', retryable: false };
    return { kind: 'ok', value: testDetails(card.partnerCardId, card.last4, card.expMonth, card.expYear, nameOnCard) };
  }

  verifyWebhook(headers: Record<string, string | string[] | undefined>, rawBody: Buffer): boolean {
    return hmacValid(this.webhookSecret, rawBody, header(headers, 'x-oneova-signature'));
  }

  /** Test helper: the signature for [rawBody]. */
  sign(rawBody: Buffer): string {
    return crypto.createHmac('sha256', this.webhookSecret ?? '').update(rawBody).digest('hex');
  }

  parseWebhook(body: unknown): CardEvent | null {
    const b = body as Record<string, unknown> | null;
    const types = ['purchase.request', 'purchase.reversed', 'purchase.refunded', 'purchase.settled'];
    if (!b || !types.includes(String(b.type))) return null;
    const amountMinor = Number(b.amountMinor);
    const eventId = String(b.eventId ?? '');
    const purchaseId = String(b.purchaseId ?? '');
    if (!Number.isSafeInteger(amountMinor) || amountMinor <= 0) return null;
    if (!/^[A-Za-z0-9_-]{8,64}$/.test(eventId) || !/^[A-Za-z0-9_-]{8,64}$/.test(purchaseId)) return null;
    const country = String(b.merchantCountry ?? '').toUpperCase();
    return {
      type: b.type as CardEvent['type'],
      eventId,
      purchaseId,
      partnerCardId: String(b.cardId ?? ''),
      amountMinor,
      currency: String(b.currency ?? '').toUpperCase(),
      merchant: String(b.merchant ?? 'Shop').replace(/[\r\n]/g, ' ').slice(0, 60),
      merchantCountry: /^[A-Z]{2}$/.test(country) ? country : null,
      online: b.online === true,
    };
  }

  decisionReply(d: PurchaseDecision) {
    return { status: 200, body: { approved: d.approve, reason: d.reason } };
  }
}
