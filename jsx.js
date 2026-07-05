const VNode = Symbol()

export const mark = v => (v[VNode] = v, v)

export const isVNode = v => v?.[VNode] === v

export const Fragment = args => args.children

export function jsx(type, args, key) {

	(args ??= {}).nodeName = type

	if (key != null) args.key = key

	return mark(args)
}

export const jsxs = jsx

export const jsxDEV = jsx
