import {createRoot} from 'react-dom/client';
import ExistingObligationPanel from './components/installments/ExistingObligationPanel';
createRoot(document.getElementById('root')!).render(<ExistingObligationPanel refresh={async()=>{}}/>);
