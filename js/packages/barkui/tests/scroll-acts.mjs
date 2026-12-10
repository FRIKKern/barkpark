import ts from 'typescript'
import { ACTS } from '../check/motion.mjs'

const methods = new Map(Object.entries(ACTS).flatMap(([kind, { methods, option }]) =>
  (methods ?? []).map((name) => [name, { kind, option }])))
const positions = new Map(Object.entries(ACTS).flatMap(([kind, { positions }]) =>
  (positions ?? []).map((name) => [name, kind])))

function stringValue(node) {
  const value = ts.skipParentheses(node)
  if (ts.isStringLiteralLike(value)) return value.text
  if (ts.isBinaryExpression(value) && value.operatorToken.kind === ts.SyntaxKind.PlusToken) {
    const left = stringValue(value.left)
    const right = stringValue(value.right)
    if (left !== undefined && right !== undefined) return left + right
  }
}

function propertyName(node) {
  if (ts.isIdentifier(node)) return node.text
  if (ts.isComputedPropertyName(node)) return stringValue(node.expression)
  if (ts.isStringLiteralLike(node) || ts.isNumericLiteral(node)) return node.text
}

function memberName(node) {
  if (ts.isPropertyAccessExpression(node)) return node.name.text
  if (ts.isElementAccessExpression(node)) return stringValue(node.argumentExpression)
}

function isScrollPositionWrite(node) {
  const { SyntaxKind } = ts
  // Follow assignment patterns outward until we reach the write or a read.
  while (node.parent) {
    const parent = node.parent
    switch (parent.kind) {
      case SyntaxKind.BinaryExpression: {
        const operator = parent.operatorToken.kind
        return parent.left === node && operator >= SyntaxKind.FirstAssignment && operator <= SyntaxKind.LastAssignment
      }
      case SyntaxKind.PrefixUnaryExpression:
      case SyntaxKind.PostfixUnaryExpression:
        return parent.operand === node &&
          (parent.operator === SyntaxKind.PlusPlusToken || parent.operator === SyntaxKind.MinusMinusToken)
      case SyntaxKind.ForInStatement:
      case SyntaxKind.ForOfStatement:
        return parent.initializer === node
      case SyntaxKind.ParenthesizedExpression:
      case SyntaxKind.NonNullExpression:
      case SyntaxKind.ArrayLiteralExpression:
      case SyntaxKind.SpreadElement:
        node = parent
        break
      case SyntaxKind.PropertyAssignment:
        if (parent.initializer !== node) return false
        node = parent.parent
        break
      case SyntaxKind.SpreadAssignment:
        node = parent.parent
        break
      default:
        return false
    }
  }
  return false
}

function methodName(node, member, getBindings) {
  if (ts.isBindingElement(node) && ts.isObjectBindingPattern(node.parent)) {
    return propertyName(node.propertyName ?? node.name)
  }
  if (!ts.isIdentifier(node) || !methods.has(node.text)) return member
  const parent = node.parent
  if (ts.isPropertyAccessExpression(parent) && parent.name === node) return
  if ((ts.isExpressionNode(node) || ts.isShorthandPropertyAssignment(parent)) &&
      !getBindings().resolveName(node.text, node, ts.SymbolFlags.Value, false)) return node.text
}

function invocation(node) {
  while (ts.isParenthesizedExpression(node.parent)) node = node.parent
  const parent = node.parent
  if (ts.isCallExpression(parent) && parent.expression === node) return { args: parent.arguments }
  if (parent.expression !== node) return
  const invoke = memberName(parent)
  const call = parent.parent
  if (!ts.isCallExpression(call) || call.expression !== parent) return
  if (invoke === 'call') return { args: call.arguments.slice(1) }
  if (invoke === 'bind') return {}
  if (invoke === 'apply') {
    const list = call.arguments.length === 2 && ts.skipParentheses(call.arguments[1])
    return { args: list && ts.isArrayLiteralExpression(list) ? list.elements : undefined }
  }
}

function holdsOption(args, option) {
  if (args?.length !== 1) return false
  const options = ts.skipParentheses(args[0])
  if (!ts.isObjectLiteralExpression(options)) return false
  // A later property or spread can replace behavior. Read the last definition we can prove.
  for (const property of [...options.properties].reverse()) {
    if (ts.isSpreadAssignment(property)) return false
    const name = propertyName(property.name)
    if (name === undefined) return false
    if (name === 'behavior') {
      return ts.isPropertyAssignment(property) && stringValue(property.initializer) === option
    }
  }
  return false
}

/** Read JavaScript syntax so a scroll reports its own arguments and source line. A reference used indirectly
    without readable arguments is red, as is a write to a scroll position. */
export function scrollActs(file, source) {
  const tree = ts.createSourceFile(file, source, ts.ScriptTarget.Latest, true, ts.ScriptKind.JS)
  const lineAt = (offset) => tree.getLineAndCharacterOfPosition(offset).line + 1
  const [error] = tree.parseDiagnostics
  if (error) throw new Error(`check/${file}:${lineAt(error.start)}: ${ts.flattenDiagnosticMessageText(error.messageText, '\n')}`)
  // Only bare scroll names need scope resolution to distinguish a browser global from a local binding.
  let bindings
  function getBindings() {
    if (bindings) return bindings
    const options = { allowJs: true, noLib: true, noResolve: true, types: [] }
    const host = ts.createCompilerHost(options)
    host.getSourceFile = (name) => name === file ? tree : undefined
    bindings = ts.createProgram([file], options, host).getTypeChecker()
    return bindings
  }
  const acts = []
  function visit(node) {
    const member = memberName(node)
    const method = methods.get(methodName(node, member, getBindings))
    const position = positions.get(member)
    if (method) {
      const call = invocation(node)
      // The capture also uses .scroll as a coordinate field. Count the member when used as a function.
      if (member !== 'scroll' || call) {
        acts.push({ kind: method.kind, line: lineAt(node.getStart(tree)), held: holdsOption(call?.args, method.option) })
      }
    } else if (position && isScrollPositionWrite(node)) {
      acts.push({ kind: position, line: lineAt(node.getStart(tree)), held: false })
    }
    ts.forEachChild(node, visit)
  }
  ts.forEachChild(tree, visit)
  return acts
}
