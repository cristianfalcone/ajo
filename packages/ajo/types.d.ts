declare module 'ajo' {

	type Tag = keyof (HTMLElementTagNameMap & SVGElementTagNameMap)

	type Type = Tag | (string & {}) | Stateless<any> | Stateful<any, any>

	type Children = unknown

	type Args = Record<string, unknown>

	type VNode = {
		nodeName: Type,
		children?: Children,
		[key: string]: unknown,
	}

	type ElementType<TTag> = TTag extends keyof HTMLElementTagNameMap
		? HTMLElementTagNameMap[TTag]
		: TTag extends keyof SVGElementTagNameMap
		? SVGElementTagNameMap[TTag]
		: object

	type SpecialAttrs<TElement> = {
		key: string | number,
		skip: boolean,
		memo: unknown,
		ref: (el: TElement | null) => void,
	} & ElementChildrenAttribute

	type PropertySetter<TTag> = {
		[K in keyof ElementType<TTag> as `set:${Exclude<K, symbol>}`]: ElementType<TTag>[K]
	}

	type AttrSetter = {
		[key: `attr:${string}`]: unknown
	}

	type CommonAttrs = {
		class: string | boolean | null,
		style: string | boolean | null,
		xmlns: string,
	}

	type Stateless<TArgs extends Args = {}> = (args: TArgs) => Children

	type Stateful<TArgs extends Args = {}, TTag extends string = 'div'> = {
		(this: Host<ElementType<TTag>, TArgs>, args: TArgs): Iterator<Children>
	} & (TTag extends 'div' ? { is?: TTag } : { is: TTag }) & {
		attrs?: Partial<PropertySetter<TTag> & CommonAttrs> & Args,
	}

	type Component<TArgs extends Args = {}> = Stateless<TArgs> | Stateful<TArgs>

	type StatefulArgs<TArgs, TTag> =
		Partial<SpecialAttrs<Host<ElementType<TTag>, TArgs>> & PropertySetter<TTag>> &
		AttrSetter &
		TArgs

	type Host<TElement extends object = HTMLElement, TArgs = Args> = TElement & {
		[Symbol.iterator](): Iterator<TArgs>,
		signal: AbortSignal,
		next: {
			(): undefined,
			<R>(fn: (this: Host<TElement, TArgs>, args: TArgs) => R): R,
		},
		throw: (value?: unknown) => void,
		return: (deep?: boolean) => void,
	}

	type HTMLIntrinsicElements = {
		[TTag in Tag]: Partial<PropertySetter<TTag> & SpecialAttrs<ElementType<TTag>> & CommonAttrs> & Args
	}

	interface IntrinsicElements extends HTMLIntrinsicElements { }

	type ElementChildrenAttribute = { children: Children }

	type WithChildren<T extends Args = {}> = T & Partial<ElementChildrenAttribute>

	type ManagedAttributes<C, P> =
		C extends (...args: any) => Iterator<any>
			? C extends { is?: infer TTag }
				? StatefulArgs<P, TTag & string>
				: P
			: P

	function render(h: Children, el: ParentNode, child?: ChildNode | null, ref?: ChildNode | null): void
}

declare module 'ajo/context' {
	import type { Host } from 'ajo'

	function context<T>(fallback?: T): {
		(): T
		<V extends T>(value: V): V
	}
	/** Returns the active stateful host, or null when none is active. */
	function current(): Host<object, any> | null
	/** Sets the active host and returns it. Pass null to clear it. */
	function current<H extends Host<object, any> | null>(host: H): H
}

declare module 'ajo/html' {
	function render(h: import('ajo').Children): string
}

declare module 'ajo/jsx-runtime' {
	import { Type, Args, VNode, ElementChildrenAttribute, IntrinsicElements as _IE } from 'ajo'
	export function Fragment({ children }: ElementChildrenAttribute): typeof children
	export function jsx(type: Type, args: Args | null, key?: string | number): VNode
	export { jsx as jsxs, jsx as jsxDEV }
	export namespace JSX {
		type ElementChildrenAttribute = import('ajo').ElementChildrenAttribute
		type LibraryManagedAttributes<C, P> = import('ajo').ManagedAttributes<C, P>
		interface IntrinsicElements extends _IE { }
	}
}

declare module 'ajo/jsx-dev-runtime' {
	export * from 'ajo/jsx-runtime'
}
