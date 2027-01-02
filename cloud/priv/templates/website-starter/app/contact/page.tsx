import { canShowContactForm } from './contact-server'
import ContactForm from './contact-form'

// Read the deployment settings at request time, even if the build had no token.
export const dynamic = 'force-dynamic'

export default async function ContactPage() {
  return <ContactForm available={await canShowContactForm()} />
}
