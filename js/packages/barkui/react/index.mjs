// UI SDK's entries register their elements when a browser registry exists.
import '@ui-sdk/web/button'
import '@ui-sdk/web/field'
import '@ui-sdk/web/input'
import '@ui-sdk/web/select'
import '@ui-sdk/web/dialog'
import '@ui-sdk/web/menu'
import '@ui-sdk/web/tabs'

export {
  Button,
  TextField, TextFieldInput, TextFieldLabel, TextFieldDescription, TextFieldError,
  Select, SelectTrigger, SelectValue, SelectContent, SelectItem, SelectItemIndicator,
  Dialog, DialogTrigger, DialogContent, DialogTitle, DialogDescription, DialogClose,
  Menu, MenuTrigger, MenuContent, MenuItem,
  Tabs, TabsList, TabsTab, TabsPanel, TabsIndicator,
} from './components.mjs'
