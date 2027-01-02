'use server'

import { headers } from 'next/headers'
import { revalidateBarkpark } from '@barkpark/nextjs/revalidate'
import { barkparkClient } from '../../barkpark.config'
import { contactToken } from './contact-server'
import { publicSubmissionMessage, serverLogDetail } from '../../lib/submission-error'
import {
  HONEYPOT_FIELD,
  clientKey,
  contactFieldError,
  createContactRateLimiter,
  isHoneypotFilled,
} from '../../lib/contact-guard'

// Per-server-instance limiter (in memory) — see lib/contact-guard.ts for what
// that does and does not cover.
const limiter = createContactRateLimiter()

const THANKS = 'Thanks \u2014 we\u2019ll be in touch.'

export interface ContactFormState {
  ok: boolean
  message: string
}

export async function submitContact(
  _prev: ContactFormState,
  formData: FormData,
): Promise<ContactFormState> {
  // Check the opt-in on direct submissions too. The API enforces write access.
  const token = contactToken()
  if (!token) {
    return { ok: false, message: 'We’re not accepting messages through this site right now.' }
  }

  const name = String(formData.get('name') ?? '').trim()
  const email = String(formData.get('email') ?? '').trim()
  const message = String(formData.get('message') ?? '').trim()

  const fieldError = contactFieldError({ name, email, message })
  if (fieldError !== null) return { ok: false, message: fieldError }

  // A filled honeypot gets the normal answer and no write.
  if (isHoneypotFilled(formData.get(HONEYPOT_FIELD))) return { ok: true, message: THANKS }

  if (!limiter.allow(clientKey(await headers()))) {
    return { ok: false, message: 'Too many messages from here just now. Please try again later.' }
  }

  try {
    const writeClient = barkparkClient.withConfig({ token })
    const { results } = await writeClient.create({
      _type: 'contact',
      name,
      email,
      message,
      receivedAt: new Date().toISOString(),
    })
    const contact = results[0]
    if (typeof contact?.id !== 'string' || !contact.id.trim()) {
      throw new Error('The contact write returned no document ID.')
    }

    // Once saved, a cache failure must not invite a duplicate submission.
    try {
      const { dataset, workspace, project } = writeClient.config
      revalidateBarkpark({ dataset, workspace, project, doc_id: contact.id, type: 'contact' })
    } catch (err) {
      console.error('[contact] revalidation failed:', serverLogDetail(err))
    }
    return { ok: true, message: THANKS }
  } catch (err) {
    // The visitor is anonymous. The upstream error text can name the API host,
    // the dataset, workspace/project slugs, schema fields, or why a bearer token
    // was rejected — so it goes to the SERVER log, and the visitor gets one
    // fixed sentence that is not derived from it. See lib/submission-error.ts.
    console.error('[contact] submission failed:', serverLogDetail(err))
    return { ok: false, message: publicSubmissionMessage(err) }
  }
}
