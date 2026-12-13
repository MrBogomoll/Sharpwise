import assert from 'node:assert/strict';
import {readFileSync} from 'node:fs';
import {test} from 'node:test';
import {runInNewContext} from 'node:vm';

const read = file => readFileSync(new URL('../wwwroot/' + file, import.meta.url), 'utf8');
const lessons = JSON.parse(read('course.json')).flatMap(chapter => chapter.topics);
const lesson = lessons.find(l => l.id === 'first-program');
const task = lesson.exercises.find(t => t.id === 'challenge-2');
const drafts = new Map();
const practice = {store:{get:(key, fallback) => drafts.get(key) ?? fallback}};
runInNewContext(read('practice.js'), practice);
const {exerciseStarter, exerciseFiles, draftKey, outputMatches, outputHint} = practice;

test('one writing line per hint block, inside braces and at end of file', () => {
  const starter = exerciseStarter('{\n    // one\n    // two\n}\n// end');
  assert.equal(starter.text, '{\n    // one\n    // two\n    \n}\n// end\n');
  assert.equal(starter.selection.anchor, starter.text.indexOf('\n}'));
  assert.equal(exerciseStarter(starter.text).text, starter.text);
  const code = 'Console.WriteLine("//"); // keep';
  assert.equal(exerciseStarter(code).text, code);
  assert.equal(exerciseStarter(code).selection, undefined);
});

test('the first keystroke goes below the last hint in both screenshot exercises', () => {
  const poster = lessons.find(l => l.id === 'comments-and-blocks').exercises.find(t => t.id === 'challenge-1');
  for (const exercise of [task, poster]) {
    const starter = exerciseStarter(exercise.starter);
    assert.equal(starter.text, exercise.starter + '\n');
    assert.equal(starter.selection.anchor, starter.text.length);
  }
});

test('all editable templates have writing lines and keep their original code', () => {
  for (const l of lessons) for (const t of l.exercises) {
    if (t.answerMode === 'output') continue;
    const source = t.starter || '';
    const prepared = exerciseFiles(l,t)['Program.cs'];
    const context = l.id + '/' + t.id;
    const nonempty = s => s.split(/\r?\n/).filter(line => line.trim());
    assert.deepEqual(nonempty(prepared),nonempty(source),context);
    const lines = prepared.split('\n');
    for (const [i,line] of lines.entries()) {
      if (!/^\s*\/\//.test(line) || /^\s*\/\//.test(lines[i+1])) continue;
      assert.equal(lines[i+1],line.match(/^\s*/)[0],context);
    }
  }
});

test('old reset templates receive a line but custom drafts are left alone', () => {
  const key = draftKey(lesson,task);
  drafts.set(key,task.starter);
  assert.equal(exerciseFiles(lesson,task)['Program.cs'],task.starter + '\n');
  for (const draft of ['', '// my note', task.starter + '\n// my code\nConsole.WriteLine(1);']) {
    drafts.set(key,draft);
    assert.equal(exerciseFiles(lesson,task)['Program.cs'],draft);
    assert.equal(drafts.get(key),draft);
  }
  drafts.delete(key);
});

test('printed sums keep exact spaces and the hint names the first incorrect line', () => {
  const expected = task.output;
  assert.ok(task.instruction.includes('6 + 4') && task.instruction.includes('3 + 5 + 4'));
  assert.ok(outputMatches(expected.replaceAll('\n','\r\n') + '\r\n',expected));
  for (const [correct,wrong,n] of [['6 + 4','6+4',2],['3 + 5 + 4','3+5 +  4',6]]) {
    const actual = expected.replace(correct,wrong);
    assert.equal(outputMatches(actual,expected),false);
    const hint = outputHint(actual,expected);
    assert.ok(hint.startsWith('Строка '+n+'.') && hint.includes(correct) && hint.includes('пробел'));
  }
  assert.match(outputHint(expected.replace('\n\n','\n'),expected),/Строка 4\..*пустая строка/);
  assert.match(outputHint(expected.replace('\n\n','\n\n\n'),expected),/лишнюю пустую/);
  assert.equal(outputHint(expected.replace('6 + 4','6+7'),expected),'');
  assert.equal(outputMatches('a b','ab'),false);
});
