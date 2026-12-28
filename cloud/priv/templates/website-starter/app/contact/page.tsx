'use client'

import { useActionState, useState } from 'react'
import { submitContact, type ContactFormState } from './actions'

const initial: ContactFormState = { ok: false, message: '' }

export default function ContactPage() {
  const [state, formAction, pending] = useActionState(submitContact, initial)
  // React resets the form when the action returns, also with an error, and each
  // field then goes back to its defaultValue. So the browser keeps what was sent
  // until it is known to be sent. The server never hands the text back: that
  // answer goes along with the next try, and the text would count twice against
  // `bodySizeLimit` in next.config.mjs. Without JavaScript the fields are empty
  // after an error.
  const [tried, setTried] = useState<FormData | null>(null)
  const kept = (field: string) => (state.ok ? '' : String(tried?.get(field) ?? ''))

  return (
    <div className="mx-auto max-w-lg space-y-6">
      <header className="space-y-2">
        <h1 className="text-4xl font-bold">Contact</h1>
        <p className="text-slate-600 dark:text-slate-300">
          Get in touch. Submissions create <code>contact</code> documents via the Barkpark mutate API.
        </p>
      </header>

      <form
        action={formAction}
        onSubmit={(event) => setTried(new FormData(event.currentTarget))}
        className="space-y-4"
      >
        {/* Honeypot: hidden from people and assistive tech, filled by bots
            (lib/contact-guard.ts). Leave it empty. */}
        <div aria-hidden="true" style={{ position: 'absolute', left: '-10000px' }}>
          <label>
            Leave this field empty
            <input name="bp_hp" type="text" tabIndex={-1} autoComplete="off" defaultValue="" />
          </label>
        </div>
        <label className="block">
          <span className="mb-1 block text-sm font-medium">Name</span>
          <input
            name="name"
            required
            defaultValue={kept('name')}
            className="w-full rounded border border-slate-300 bg-white px-3 py-2 dark:border-slate-700 dark:bg-slate-900"
          />
        </label>
        <label className="block">
          <span className="mb-1 block text-sm font-medium">Email</span>
          <input
            name="email"
            type="email"
            required
            defaultValue={kept('email')}
            className="w-full rounded border border-slate-300 bg-white px-3 py-2 dark:border-slate-700 dark:bg-slate-900"
          />
        </label>
        <label className="block">
          <span className="mb-1 block text-sm font-medium">Message</span>
          <textarea
            name="message"
            required
            rows={5}
            defaultValue={kept('message')}
            className="w-full rounded border border-slate-300 bg-white px-3 py-2 dark:border-slate-700 dark:bg-slate-900"
          />
        </label>
        <button
          type="submit"
          disabled={pending}
          className="rounded bg-brand px-4 py-2 font-medium text-white hover:bg-brand-dark disabled:opacity-50"
        >
          {pending ? 'Sending\u2026' : 'Send'}
        </button>
        {/* Persistent live region so screen readers announce the submit result
            (a message added to a freshly-inserted region can be missed). */}
        <p
          role="status"
          aria-live="polite"
          className={
            state.message
              ? state.ok
                ? 'text-sm text-emerald-700 dark:text-emerald-400'
                : 'text-sm text-red-700 dark:text-red-400'
              : undefined
          }
        >
          {state.message}
        </p>
      </form>
    </div>
  )
}
