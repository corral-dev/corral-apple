import { createRoot } from 'react-dom/client'
import { CorralSite } from './site'
import './index.css'

const root = document.getElementById('root')
if (!root) throw new Error('Corral site root is missing')
createRoot(root).render(<CorralSite page={location.pathname.split('/')[1] ?? ''} />)
