'use client'

import { useActionState, useSyncExternalStore } from 'react'
import { submitContact, type ContactFormState } from './actions'

const initial: ContactFormState = { ok: false, message: '' }

const sendAlone = (_previous: ContactFormState, formData: FormData) =>
  submitContact(initial, formData)
const noStore = () => () => {}

/**
 * `useActionState`, but the next try does not carry the previous answer. That
 * answer holds what the visitor typed, so a long text would count twice against
 * `bodySizeLimit` in next.config.mjs, and deleted text would be sent once more.
 *
 * With JavaScript the answer stays in the browser. Without it React writes the
 * answer into the form as a hidden field, so there the next try goes through
 * the one of the two states that has no answer yet.
 */
function useContactForm() {
  const hasScript = useSyncExternalStore(
    noStore,
    () => true,
    () => false,
  )
  const send = hasScript ? sendAlone : submitContact
  const first = useActionState(send, initial)
  const second = useActionState(send, initial)
  const [answered, empty] = second[0].message ? [second, first] : [first, second]
  const [state, sendAgain, pending] = answered
  return [state, hasScript ? sendAgain : empty[1], pending] as const
}

export default function ContactPage() {
  const [state, formAction, pending] = useContactForm()

  return (
    <div className="mx-auto max-w-lg space-y-6">
      <header className="space-y-2">
        <h1 className="text-4xl font-bold">Contact</h1>
        <p className="text-slate-600 dark:text-slate-300">
          Get in touch. Submissions create <code>contact</code> documents via the Barkpark mutate API.
        </p>
      </header>

      <form action={formAction} className="space-y-4">
        {/* Honeypot: hidden from people and assistive tech, filled by bots
            (lib/contact-guard.ts). Leave it empty. */}
        <div aria-hidden="true" style={{ position: 'absolute', left: '-10000px' }}>
          <label>
            Leave this field empty
            <input name="bp_hp" type="text" tabIndex={-1} autoComplete="off" defaultValue="" />
          </label>
        </div>
        {/* React resets the form when the action returns, also with an error.
            Each field then goes back to its defaultValue: what was typed when
            the message was not sent, empty when it was. */}
        <label className="block">
          <span className="mb-1 block text-sm font-medium">Name</span>
          <input
            name="name"
            required
            defaultValue={state.values?.name ?? ''}
            className="w-full rounded border border-slate-300 bg-white px-3 py-2 dark:border-slate-700 dark:bg-slate-900"
          />
        </label>
        <label className="block">
          <span className="mb-1 block text-sm font-medium">Email</span>
          <input
            name="email"
            type="email"
            required
            defaultValue={state.values?.email ?? ''}
            className="w-full rounded border border-slate-300 bg-white px-3 py-2 dark:border-slate-700 dark:bg-slate-900"
          />
        </label>
        <label className="block">
          <span className="mb-1 block text-sm font-medium">Message</span>
          <textarea
            name="message"
            required
            rows={5}
            defaultValue={state.values?.message ?? ''}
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
