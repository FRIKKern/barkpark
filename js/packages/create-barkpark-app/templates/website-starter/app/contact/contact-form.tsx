'use client'

import Link from 'next/link'
import { useActionState, useState } from 'react'
import { submitContact, type ContactFormState } from './actions'

const initial: ContactFormState = { ok: false, message: '' }

export default function ContactForm({ available }: { available: boolean }) {
  const [state, formAction, pending] = useActionState(submitContact, initial)
  // React resets even a failed submission to the fields' default values.
  // Keep them here so the next request never carries the previous draft.
  const [tried, setTried] = useState<FormData | null>(null)
  const kept = (field: string) => (state.ok ? '' : String(tried?.get(field) ?? ''))

  // A server refresh during a failed submission must not replace the draft.
  if (!available && !state.message && !pending) {
    return (
      <div className="mx-auto max-w-lg space-y-6">
        <h1 className="text-4xl font-bold">Contact</h1>
        <p>We’re not accepting messages through this site right now.</p>
        <Link className="underline" href="/about">Learn more about us</Link>
      </div>
    )
  }

  return (
    <div className="mx-auto max-w-lg space-y-6">
      <header className="space-y-2">
        <h1 className="text-4xl font-bold">Contact</h1>
        <p className="text-slate-600 dark:text-slate-300">
          Send us a message and include your email so we can reply.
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
