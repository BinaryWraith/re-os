package rice.jadx;

import java.awt.AWTEvent;
import java.awt.Component;
import java.awt.Container;
import java.awt.Toolkit;
import java.awt.Window;
import java.awt.event.ContainerEvent;
import java.lang.instrument.ClassFileTransformer;
import java.lang.instrument.Instrumentation;
import java.lang.reflect.Field;
import java.security.ProtectionDomain;
import javax.swing.SwingUtilities;

import org.fife.ui.rsyntaxtextarea.RSyntaxDocument;
import org.fife.ui.rsyntaxtextarea.TokenMaker;

import jadx.gui.ui.codearea.CodeArea;

/**
 * Semantic highlighting for jadx-gui, loaded with -javaagent.
 *
 * jadx's Java tokenizer labels every name as a plain identifier. This agent wraps it
 * in SemanticTokenMaker, which asks jadx what each name refers to and relabels the
 * token (method, field, parameter, local, class) so the editor theme can colour them.
 * Nothing in jadx is modified; if anything fails, jadx keeps its own tokenizer.
 */
public final class Agent {
	private static final String WRAPPED = "rice.jadx.semantic";
	private static volatile boolean started;

	public static void premain(String args, Instrumentation inst) {
		// Wait for jadx to create its main window before touching AWT, so jadx
		// sets up scaling and the look and feel first.
		inst.addTransformer(new ClassFileTransformer() {
			@Override
			public byte[] transform(ClassLoader l, String name, Class<?> c, ProtectionDomain d, byte[] b) {
				if (!started && "jadx/gui/ui/MainWindow".equals(name)) {
					started = true;
					inst.removeTransformer(this);
					Thread t = new Thread(Agent::install, "rice-jadx-semantic");
					t.setDaemon(true);
					t.start();
				}
				return null;
			}
		});
	}

	private static void install() {
		try {
			Toolkit.getDefaultToolkit().addAWTEventListener(e -> {
				if (e.getID() == ContainerEvent.COMPONENT_ADDED) {
					scan(((ContainerEvent) e).getChild());
				}
			}, AWTEvent.CONTAINER_EVENT_MASK);
			SwingUtilities.invokeLater(() -> {
				for (Window w : Window.getWindows()) {
					scan(w);
				}
			});
		} catch (Throwable t) {
			System.err.println("rice-jadx: semantic highlighting disabled: " + t);
		}
	}

	private static void scan(Component c) {
		if (c instanceof CodeArea) {
			wrap((CodeArea) c);
		} else if (c instanceof Container) {
			for (Component child : ((Container) c).getComponents()) {
				scan(child);
			}
		}
	}

	private static void wrap(CodeArea area) {
		try {
			if (!(area.getDocument() instanceof RSyntaxDocument)) {
				return;
			}
			RSyntaxDocument doc = (RSyntaxDocument) area.getDocument();
			if (doc.getProperty(WRAPPED) != null) {
				return;
			}
			Field f = RSyntaxDocument.class.getDeclaredField("tokenMaker");
			f.setAccessible(true);
			TokenMaker current = (TokenMaker) f.get(doc);
			if (current == null || current instanceof SemanticTokenMaker) {
				return;
			}
			doc.putProperty(WRAPPED, Boolean.TRUE);
			doc.setSyntaxStyle(new SemanticTokenMaker(current, area));
			area.repaint();
			if (area.getClientProperty(WRAPPED) == null) {
				area.putClientProperty(WRAPPED, Boolean.TRUE);
				area.addPropertyChangeListener("document", ev -> wrap(area));
			}
		} catch (Throwable t) {
			System.err.println("rice-jadx: could not wrap code area: " + t);
		}
	}

	private Agent() {
	}
}
