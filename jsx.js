const VNode = Symbol()

export const isVNode = v => v?.[VNode] === v

export const Fragment = args => args.children

export function jsx(type, args, key) {

	(args ??= {}).nodeName = type

	if (key != null) args.key = key

	return args[VNode] = args
}

export { jsx as jsxs, jsx as jsxDEV }
