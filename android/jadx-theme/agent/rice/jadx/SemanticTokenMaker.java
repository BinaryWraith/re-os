package rice.jadx;

import java.lang.reflect.Field;
import java.util.Map;
import java.util.WeakHashMap;
import javax.swing.Action;
import javax.swing.text.BadLocationException;
import javax.swing.text.Segment;

import org.fife.ui.rsyntaxtextarea.OccurrenceMarker;
import org.fife.ui.rsyntaxtextarea.RSyntaxDocument;
import org.fife.ui.rsyntaxtextarea.Token;
import org.fife.ui.rsyntaxtextarea.TokenImpl;
import org.fife.ui.rsyntaxtextarea.TokenMaker;

import jadx.api.JavaClass;
import jadx.api.JavaField;
import jadx.api.JavaMethod;
import jadx.api.JavaNode;
import jadx.api.JavaVariable;
import jadx.gui.ui.codearea.CodeArea;

/**
 * Wraps jadx's tokenizer and relabels plain identifiers by what jadx says they are.
 * Token types reused for the new categories (none of them occur in Java otherwise):
 *   method    -> PREPROCESSOR
 *   field     -> REGEX
 *   parameter -> VARIABLE
 *   local     -> LITERAL_BACKQUOTE
 *   class     -> DATA_TYPE
 *   package   -> MARKUP_CDATA (names in import/package lines)
 *
 * Only painting sees the new types. jadx's own code (Ctrl+click, hover
 * highlight, rename, find usages) only accepts plain identifiers, so when the
 * caller is jadx the tokens are returned exactly as jadx made them. The
 * document's one-line token cache is switched off so neither caller is handed
 * a list that was made for the other.
 */
final class SemanticTokenMaker implements TokenMaker {
	static final int METHOD = Token.PREPROCESSOR;
	static final int FIELD = Token.REGEX;
	static final int PARAM = Token.VARIABLE;
	static final int LOCAL = Token.LITERAL_BACKQUOTE;
	static final int CLASS = Token.DATA_TYPE;
	static final int PACKAGE = Token.MARKUP_CDATA;

	private final TokenMaker delegate;
	private final CodeArea area;
	private final Map<JavaVariable, Boolean> isParam = new WeakHashMap<>();

	SemanticTokenMaker(TokenMaker delegate, CodeArea area) {
		this.delegate = delegate;
		this.area = area;
	}

	@Override
	public Token getTokenList(Segment text, int initialTokenType, int startOffset) {
		Token first = delegate.getTokenList(text, initialTokenType, startOffset);
		dropDocumentCache();
		if (calledByJadx()) {
			return first;
		}
		try {
			boolean importLine = false;
			Token lead = first;
			while (lead != null && lead.getType() == Token.WHITESPACE) {
				lead = lead.getNextToken();
			}
			if (lead != null && lead.getType() == Token.RESERVED_WORD) {
				String w = lead.getLexeme();
				importLine = "import".equals(w) || "package".equals(w);
			}
			for (Token t = first; t != null && t.isPaintable(); t = t.getNextToken()) {
				if (t.getType() == Token.IDENTIFIER && t.length() > 0
						&& Character.isJavaIdentifierStart(t.charAt(0))) {
					int type = classify(t, importLine);
					if (type != Token.IDENTIFIER) {
						((TokenImpl) t).setType(type);
					}
				}
			}
		} catch (Throwable ignored) {
			// Never break painting; leave the remaining tokens as jadx made them.
		}
		return first;
	}

	/**
	 * True when the nearest caller outside RSyntaxTextArea is jadx itself (its
	 * navigation code) rather than Swing painting the editor.
	 */
	private static boolean calledByJadx() {
		return WALKER.walk(frames -> frames
				.map(StackWalker.StackFrame::getClassName)
				.filter(n -> !n.startsWith("org.fife.") && !n.startsWith("rice.jadx."))
				.findFirst()
				.map(n -> n.startsWith("jadx."))
				.orElse(false));
	}

	private static final StackWalker WALKER = StackWalker.getInstance();

	/**
	 * RSyntaxDocument keeps the token list of the last line asked for and hands
	 * it to the next caller asking for the same line. It records the line before
	 * calling the tokenizer, so resetting it here makes that list never match.
	 */
	private void dropDocumentCache() {
		try {
			if (lastLine == null) {
				Field f = RSyntaxDocument.class.getDeclaredField("lastLine");
				f.setAccessible(true);
				lastLine = f;
			}
			lastLine.setInt(area.getDocument(), -1);
		} catch (ReflectiveOperationException | RuntimeException ignored) {
			// newer RSyntaxTextArea without this cache: nothing to do
		}
	}

	private static Field lastLine;

	private int classify(Token t, boolean importLine) {
		JavaNode node = null;
		try {
			node = area.getJavaNodeAtOffset(t.getOffset());
		} catch (Throwable ignored) {
			// no metadata (e.g. code still loading)
		}
		if (node instanceof JavaMethod) {
			return ((JavaMethod) node).isConstructor() ? CLASS : METHOD;
		}
		if (node instanceof JavaField) {
			return FIELD;
		}
		if (node instanceof JavaVariable) {
			return isParameter((JavaVariable) node) ? PARAM : LOCAL;
		}
		if (node instanceof JavaClass) {
			return CLASS;
		}
		// Not in the decompiled app (framework/library calls): a name followed by '(' is a method.
		Token n = t.getNextToken();
		while (n != null && n.getType() == Token.WHITESPACE) {
			n = n.getNextToken();
		}
		if (n != null && n.length() == 1 && n.charAt(0) == '(') {
			return METHOD;
		}
		// Java naming conventions: Capitalised = class, ALL_CAPS = constant field.
		char c0 = t.charAt(0);
		if (Character.isUpperCase(c0)) {
			for (int i = 1; i < t.length(); i++) {
				if (Character.isLowerCase(t.charAt(i))) {
					return CLASS;
				}
			}
			return t.length() > 1 ? FIELD : CLASS;
		}
		if (importLine) {
			return PACKAGE;
		}
		return Token.IDENTIFIER;
	}

	/** A variable is a parameter when it is declared in the method's signature, before its body opens. */
	private boolean isParameter(JavaVariable v) {
		Boolean cached = isParam.get(v);
		if (cached != null) {
			return cached;
		}
		boolean result = false;
		try {
			int mth = v.getMth().getDefPos();
			int def = v.getDefPos();
			if (mth > 0 && def > mth) {
				String between = area.getDocument().getText(mth, def - mth);
				result = between.indexOf('{') < 0 && between.indexOf(';') < 0;
			}
		} catch (BadLocationException | RuntimeException ignored) {
			// treat as local
		}
		isParam.put(v, result);
		return result;
	}

	@Override
	public boolean getMarkOccurrencesOfTokenType(int type) {
		return type == METHOD || type == FIELD || type == PARAM || type == LOCAL || type == CLASS || type == PACKAGE
				|| delegate.getMarkOccurrencesOfTokenType(type);
	}

	@Override public void addNullToken() { delegate.addNullToken(); }
	@Override public void addToken(char[] a, int s, int e, int type, int off) { delegate.addToken(a, s, e, type, off); }
	@Override public int getClosestStandardTokenTypeForInternalType(int type) { return delegate.getClosestStandardTokenTypeForInternalType(type); }
	@Override public boolean getCurlyBracesDenoteCodeBlocks(int lang) { return delegate.getCurlyBracesDenoteCodeBlocks(lang); }
	@Override public int getLastTokenTypeOnLine(Segment text, int initialTokenType) { return delegate.getLastTokenTypeOnLine(text, initialTokenType); }
	@Override public String[] getLineCommentStartAndEnd(int lang) { return delegate.getLineCommentStartAndEnd(lang); }
	@Override public Action getInsertBreakAction() { return delegate.getInsertBreakAction(); }
	@Override public OccurrenceMarker getOccurrenceMarker() { return delegate.getOccurrenceMarker(); }
	@Override public boolean getShouldIndentNextLineAfter(Token t) { return delegate.getShouldIndentNextLineAfter(t); }
	@Override public boolean isIdentifierChar(int lang, char ch) { return delegate.isIdentifierChar(lang, ch); }
	@Override public boolean isMarkupLanguage() { return delegate.isMarkupLanguage(); }
}
