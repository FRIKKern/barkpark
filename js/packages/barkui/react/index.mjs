// UI SDK's entries register their elements when a browser registry exists.
import '../sdk/action/button.mjs'
import '../sdk/form/field.mjs'
import '../sdk/form/input.mjs'
import '../sdk/form/select.mjs'
import '../sdk/overlay/dialog.mjs'
import '../sdk/overlay/menu.mjs'
import '../sdk/navigation/tabs.mjs'

export {
  Button,
  TextField, TextFieldInput, TextFieldLabel, TextFieldDescription, TextFieldError,
  Select, SelectTrigger, SelectValue, SelectContent, SelectItem, SelectItemIndicator,
  Dialog, DialogTrigger, DialogContent, DialogTitle, DialogDescription, DialogClose,
  Menu, MenuTrigger, MenuContent, MenuItem,
  Tabs, TabsList, TabsTab, TabsPanel, TabsIndicator,
} from './components.mjs'
