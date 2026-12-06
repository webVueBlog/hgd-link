const reveals = document.querySelectorAll('.reveal');
const io = new IntersectionObserver((entries) => {
  for (const entry of entries) {
    if (entry.isIntersecting) {
      entry.target.classList.add('in');
      io.unobserve(entry.target);
    }
  }
}, { rootMargin: '0px 0px -8% 0px', threshold: 0.06 });
reveals.forEach((el) => io.observe(el));

const sections = [...document.querySelectorAll('section[id]')];
const links = [...document.querySelectorAll('.nav a')];
const onScroll = () => {
  const y = window.scrollY + 120;
  let current = '';
  for (const section of sections) {
    if (section.offsetTop <= y) current = section.id;
  }
  for (const link of links) {
    link.style.color = link.getAttribute('href') === `#${current}` ? 'var(--text)' : '';
  }
};
window.addEventListener('scroll', onScroll, { passive: true });
onScroll();

// Keep the sticky header from covering anchors.
document.querySelectorAll('a[href^="#"]').forEach((a) => {
  a.addEventListener('click', (event) => {
    const id = a.getAttribute('href');
    if (!id || id === '#') return;
    const target = document.querySelector(id);
    if (!target) return;
    event.preventDefault();
    const top = target.getBoundingClientRect().top + window.scrollY - 76;
    window.scrollTo({ top, behavior: 'smooth' });
    history.replaceState(null, '', id);
  });
});
