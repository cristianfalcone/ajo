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

	interface Defaults { }

	type DefaultTag = Defaults extends { tag: infer T extends string } ? T : 'div'

	const defaults: { tag: string }

	type Stateless<TArgs extends Args = {}> = (args: TArgs) => Children

	type Stateful<TArgs extends Args = {}, TTag extends string = DefaultTag> = {
		(this: Host<ElementType<TTag>, TArgs>, args: TArgs): Iterator<Children>
	} & (TTag extends DefaultTag ? { is?: TTag } : { is: TTag }) & {
		attrs?: Partial<PropertySetter<TTag> & CommonAttrs> & Args,
		args?: Partial<TArgs>,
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

	function stateful<TArgs extends Args, TTag extends string = DefaultTag>(
		fn: (this: Host<ElementType<TTag>, TArgs>, args: TArgs) => Iterator<Children>,
		is?: TTag
	): Stateful<TArgs, TTag>
}

declare module 'ajo/context' {
	function context<T>(fallback?: T): {
		(): T
		<V extends T>(value: V): V
	}
	function current(): import('ajo').Host<object, any> | null
}

declare module 'ajo/html' {
	const defaults: { tag: string }
	function render(h: import('ajo').Children): string
	function html(h: import('ajo').Children, emit: (chunk: string) => void): void
}

declare module 'ajo/jsx-runtime' {
	import { Type, Args, VNode, ElementChildrenAttribute, IntrinsicElements as _IE } from 'ajo'
	export function Fragment({ children }: ElementChildrenAttribute): typeof children
	export function jsx(type: Type, args: Args | null, key?: string | number): VNode
	export function jsxs(type: Type, args: Args | null, key?: string | number): VNode
	export function jsxDEV(type: Type, args: Args | null, key?: string | number): VNode
	export namespace JSX {
		type ElementChildrenAttribute = import('ajo').ElementChildrenAttribute
		type LibraryManagedAttributes<C, P> = import('ajo').ManagedAttributes<C, P>
		interface IntrinsicElements extends _IE { }
	}
}

declare module 'ajo/jsx-dev-runtime' {
	import { IntrinsicElements as _IE } from 'ajo'
	export { Fragment, jsx, jsxs, jsxDEV } from 'ajo/jsx-runtime'
	export namespace JSX {
		type ElementChildrenAttribute = import('ajo').ElementChildrenAttribute
		type LibraryManagedAttributes<C, P> = import('ajo').ManagedAttributes<C, P>
		interface IntrinsicElements extends _IE { }
	}
}

declare namespace JSX {
	type ElementChildrenAttribute = import('ajo').ElementChildrenAttribute
	type LibraryManagedAttributes<C, P> = import('ajo').ManagedAttributes<C, P>
	type IntrinsicElements = import('ajo').IntrinsicElements
}
